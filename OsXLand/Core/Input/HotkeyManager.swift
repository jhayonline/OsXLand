import Cocoa
import Carbon

class HotkeyManager {
    fileprivate var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var healthCheckTimer: Timer?
    #if DEBUG
    private var debugPressObserver: NSObjectProtocol?
    #endif
    fileprivate let stateLock = NSLock()
    private let physicalKeys: PhysicalCapsLockReading
    private let hasKeyboardAccess: () -> Bool
    private var lastPhysicalOpenFailure: IOReturn?

    private var doubleTapCapsLock = false
    private var doubleTap = SuperDoubleTap()
    private let now: () -> TimeInterval
    private let toggleCapsLock: () -> Void

    private var missWatch = SuperMissWatch()
    private var lastKeyEventAt: TimeInterval?
    private let scheduleMissCheck: (TimeInterval, @escaping () -> Void) -> Void

    init(physicalKeys: PhysicalCapsLockReading = PhysicalKeyMonitor(),
         hasKeyboardAccess: @escaping () -> Bool = { PhysicalKeyMonitor.hasAccess },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         toggleCapsLock: @escaping () -> Void = { DispatchQueue.main.async { KeyRemapper.toggleCapsLock() } },
         scheduleMissCheck: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.physicalKeys = physicalKeys
        self.hasKeyboardAccess = hasKeyboardAccess
        self.now = now
        self.toggleCapsLock = toggleCapsLock
        self.scheduleMissCheck = scheduleMissCheck
        physicalKeys.onRelease = { [weak self] in self?.physicalCapsLockReleased() }
        physicalKeys.onPress = { [weak self] in self?.physicalCapsLockPressed() }
    }

    var onSuperMiss: ((SuperMissWatch.Miss) -> Void)?

    var onAction: ((Action) -> Void)?

    var sharesHomeMonitor: ((Int, Int) -> Bool)?
    private let switchCoalescer = SwitchCoalescer()

    var onSuperKeyDown: (() -> Void)?

    var onSuperKeyUp: (() -> Void)?

    fileprivate var superKeyDown = false
    private var ignoredSuperRelease = false
    private var superKey: SuperKey = .capsLock
    private var pressedModifierKeyCodes: Set<UInt16> = []

    private var keybinds: [Keybind] = Keybind.defaults
    private var tilingEnabled = true
    private var keybindMap: [UInt32: Keybind] = [:]

    private static func packKey(_ keyCode: UInt16, _ modifiers: ModifierFlags) -> UInt32 {
        UInt32(keyCode) << 16 | UInt32(modifiers.rawValue & 0xFFFF)
    }

    func updateKeybinds(_ binds: [Keybind]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        keybinds = binds
        keybindMap = [:]
        for bind in binds {
            keybindMap[Self.packKey(bind.keyCode, bind.modifiers)] = bind
        }
    }

    func updateTilingEnabled(_ enabled: Bool) {
        stateLock.lock()
        tilingEnabled = enabled
        if !enabled, !superKey.keepsShortcutsWhilePaused {
            setSuperKeyDown(false)
            ignoredSuperRelease = false
        }
        stateLock.unlock()
    }

    func updateDoubleTapCapsLock(_ on: Bool) {
        stateLock.lock()
        doubleTapCapsLock = on
        doubleTap.reset()
        stateLock.unlock()
    }

    static func actionIsAvailable(_ action: Action, tilingEnabled: Bool) -> Bool {
        tilingEnabled || action == .toggleTiling || action == .showKeybinds
            || action == .showWorkspaceOverview
    }

    static func ignoresAutorepeat(_ action: Action) -> Bool {
        switch action {
        case .toggleTiling, .moveToNextEmptyWorkspace, .toggleMaximize, .runCommand, .retileAll,
             .showWindowRules, .toggleCustomScratchpad,
             .swapDirection, .moveWindowToMonitor, .moveToWorkspace, .moveToWorkspaceAndFollow,
             .toggleFloating, .toggleSplit:
            return true
        default:
            return false
        }
    }

    static func shouldDispatchAction(
        _ action: Action,
        tilingEnabled: Bool,
        isRepeat: Bool
    ) -> Bool {
        actionIsAvailable(action, tilingEnabled: tilingEnabled)
            && !(ignoresAutorepeat(action) && isRepeat)
    }

    func updateSuperKey(_ key: SuperKey) {
        stateLock.lock()
        superKey = key
        superKeyDown = false
        ignoredSuperRelease = false
        pressedModifierKeyCodes.removeAll()
        doubleTap.reset()
        missWatch.reset()
        stateLock.unlock()
        hyprLog(.debug, .lifecycle, "super key set to \(key.displayName)")
        refreshPhysicalKeyMonitor()
    }

    func refreshPhysicalKeyMonitor(runLoop: CFRunLoop? = nil) {
        stateLock.lock()
        let key = superKey
        stateLock.unlock()
        let loop = runLoop ?? tapRunLoop

        guard key.usesCapsLockRemap, let loop else {
            if physicalKeys.isActive {
                stopPhysicalKeyMonitor(reason: "SUPER key is \(key.displayName)")
            }
            return
        }

        let granted = hasKeyboardAccess()
        if physicalKeys.isActive {
            if !granted {
                stopPhysicalKeyMonitor(reason: "keyboard access was revoked")
            }
            return
        }
        guard granted else { return }

        let result = physicalKeys.start(on: loop)
        if result == kIOReturnSuccess {
            lastPhysicalOpenFailure = nil
            hyprLog(.notice, .hotkey, "physical key monitor started")
        } else {
            if lastPhysicalOpenFailure != result {
                hyprLog(.notice, .hotkey, "physical key monitor failed to open (0x\(String(UInt32(bitPattern: result), radix: 16)))")
            }
            lastPhysicalOpenFailure = result
        }
    }

    private func stopPhysicalKeyMonitor(reason: String) {
        physicalKeys.stop()
        hyprLog(.notice, .hotkey, "physical key monitor stopped — \(reason)")
        stateLock.lock()
        if ignoredSuperRelease {
            ignoredSuperRelease = false
            setSuperKeyDown(false)
        }
        stateLock.unlock()
    }

    func start() {
        stateLock.lock()
        let alreadyStarted = eventTap != nil
        stateLock.unlock()
        guard !alreadyStarted else { return }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyCallback,
            userInfo: refcon
        ) else {
            hyprLog(.debug, .lifecycle, "event tap creation failed")
            hyprLog(.debug, .lifecycle, "AXIsProcessTrusted=\(AXIsProcessTrusted())")
            return
        }

        stateLock.lock()
        eventTap = tap
        stateLock.unlock()
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        runLoopSource = source

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.tapRunLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "OsXLand.EventTap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        ready.wait()

        refreshPhysicalKeyMonitor()
        startTapHealthCheck()
        #if DEBUG
        debugPressObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.jhayonline.OsXLand.debug.capsLockPressed"), object: nil, queue: .main
        ) { [weak self] _ in
            hyprLog(.notice, .hotkey, "debug: stand-in physical Caps Lock down")
            self?.physicalCapsLockPressed()
        }
        #endif
        hyprLog(.debug, .lifecycle, "event tap started on dedicated thread, \(keybinds.count) keybinds (\(superKey.displayName) = SUPER key)")
    }

    func stop() {
        healthCheckTimer?.invalidate()
        healthCheckTimer = nil
        #if DEBUG
        if let observer = debugPressObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            debugPressObserver = nil
        }
        #endif
        physicalKeys.stop()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let rl = tapRunLoop {
            if let source = runLoopSource {
                CFRunLoopRemoveSource(rl, source, .commonModes)
            }
            CFRunLoopStop(rl)
        }
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        stateLock.lock()
        eventTap = nil
        superKeyDown = false
        ignoredSuperRelease = false
        pressedModifierKeyCodes.removeAll()
        stateLock.unlock()
    }

    fileprivate func tapForCallback() -> CFMachPort? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return eventTap
    }

    private func startTapHealthCheck() {
        healthCheckTimer?.invalidate()
        let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, let tap = self.eventTap else { return }
            self.refreshPhysicalKeyMonitor()
            if !CGEvent.tapIsEnabled(tap: tap) {
                hyprLog(.notice, .hotkey, "health check found event tap disabled — re-enabling")
                CGEvent.tapEnable(tap: tap, enable: true)
                self.resetTrackingAfterTapInterruption()
            }
        }
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        healthCheckTimer = timer
    }

    func resetTrackingAfterTapInterruption() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if superKeyDown {
            hyprLog(.notice, .hotkey, "resetting stuck superKeyDown after tap interruption")
        }
        setSuperKeyDown(false)
        ignoredSuperRelease = false
        pressedModifierKeyCodes.removeAll()
        physicalKeys.reset()
    }

    private func physicalCapsLockReleased() {
        stateLock.lock()
        defer { stateLock.unlock() }
        let wasIgnored = ignoredSuperRelease
        ignoredSuperRelease = false
        guard superKey.usesCapsLockRemap, superKeyDown else { return }
        if wasIgnored {
            hyprLog(.notice, .hotkey, "Caps Lock physically released — ending SUPER")
        }
        setSuperKeyDown(false, released: true)
    }

    private func physicalCapsLockPressed() {
        stateLock.lock()
        let pressAt = now()
        let watch = superKey.usesCapsLockRemap && tilingEnabled && !superKeyDown
        stateLock.unlock()
        guard watch else { return }
        scheduleMissCheck(SuperMissWatch.grace) { [weak self] in
            self?.checkMissedPress(at: pressAt)
        }
    }

    func checkMissedPress(at pressAt: TimeInterval) {
        stateLock.lock()
        let miss = superKey.usesCapsLockRemap && tilingEnabled
            ? missWatch.check(pressAt: pressAt, now: now())
            : nil
        stateLock.unlock()
        guard let miss else { return }
        onSuperMiss?(miss)
    }

    func claimSecureInputNotice() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return missWatch.claimNotice()
    }

    var isTapEnabled: Bool? {
        stateLock.lock()
        let tap = eventTap
        stateLock.unlock()
        return tap.map { CGEvent.tapIsEnabled(tap: $0) }
    }

    var secondsSinceLastKeyEvent: TimeInterval? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastKeyEventAt.map { now() - $0 }
    }

    func reenableTapAfterMiss() {
        stateLock.lock()
        let tap = eventTap
        stateLock.unlock()
        guard let tap, !CGEvent.tapIsEnabled(tap: tap) else { return }
        hyprLog(.notice, .hotkey, "missed SUPER press found event tap disabled — re-enabling")
        CGEvent.tapEnable(tap: tap, enable: true)
        resetTrackingAfterTapInterruption()
    }

    private func isSuperKeyActuallyDown(eventFlags: CGEventFlags) -> Bool? {
        guard let nativeFlag = superKey.nativeModifierFlag else { return nil }
        guard eventFlags.contains(nativeFlag) else { return false }
        if let deviceMask = SuperKey.deviceModifierMask(for: superKey.keyCode),
           let siblingKeyCode = SuperKey.siblingModifierKeyCode(for: superKey.keyCode),
           let siblingMask = SuperKey.deviceModifierMask(for: siblingKeyCode) {
            let raw = eventFlags.rawValue
            if (raw & (deviceMask | siblingMask)) != 0 {
                return (raw & deviceMask) != 0
            }
        }
        return true
    }

    func handleEvent(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        lastKeyEventAt = now()
        trackModifierState(type, event, keyCode)

        if keyCode == superKey.keyCode {
            if !tilingEnabled, !superKey.keepsShortcutsWhilePaused { return event }
            if type == .keyDown {
                setSuperKeyDown(true)
            } else if type == .keyUp {
                if superKey.usesCapsLockRemap, physicalKeys.isActive, physicalKeys.isCapsLockDown {
                    if superKeyDown && !ignoredSuperRelease {
                        hyprLog(.notice, .hotkey, "ignoring SUPER release — Caps Lock is still physically held")
                    }
                    ignoredSuperRelease = superKeyDown
                } else {
                    ignoredSuperRelease = false
                    setSuperKeyDown(false, released: true)
                }
            } else if type == .flagsChanged, superKey.isNativeModifier {
                setSuperKeyDown(pressedModifierKeyCodes.contains(keyCode), released: true)
            }
            return tilingEnabled ? nil : event
        }

        if type != .keyUp { doubleTap.otherKeyDown() }

        if type == .flagsChanged, superKeyDown, superKey.isNativeModifier,
           !pressedModifierKeyCodes.contains(superKey.keyCode) {
            hyprLog(.notice, .hotkey, "stale superKeyDown detected on flagsChanged keyCode=\(keyCode) — HID says \(superKey.displayName) is up; clearing")
            setSuperKeyDown(false)
        }

        if type == .keyDown {
            reconcileModifierState(with: event.flags)
        }
        if type == .keyDown, superKeyDown, isSuperKeyActuallyDown(eventFlags: event.flags) == false {
            hyprLog(.notice, .hotkey, "stale superKeyDown detected on keyCode=\(keyCode) — HID says \(superKey.displayName) is up; clearing")
            pressedModifierKeyCodes.remove(superKey.keyCode)
            setSuperKeyDown(false)
        }

        guard type == .keyDown else { return event }

        let flags = ModifierFlags.from(eventFlags(for: event), superDown: superKeyDown)

        let packed = HotkeyManager.packKey(keyCode, flags)
        if let bind = keybindMap[packed] {
            let action = bind.action
            guard Self.actionIsAvailable(action, tilingEnabled: tilingEnabled) else {
                return event
            }
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard Self.shouldDispatchAction(
                action, tilingEnabled: tilingEnabled, isRepeat: isRepeat) else {
                return nil
            }
            hyprLog(.debug, .lifecycle,
                    "matched: \(ActionDispatcher.discriminator(for: action))")
            let token = switchCoalescer.enqueue(action)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let (run, merged) = self.switchCoalescer.admit(action, token: token, sameMonitor: { a, b in
                    self.sharesHomeMonitor?(a, b) ?? false
                }) else {
                    if case .switchWorkspace = action {
                        hyprLog(.debug, .lifecycle, "coalesced: \(ActionDispatcher.discriminator(for: action))")
                    }
                    return
                }
                if merged > 1, case .cycleWorkspace(let delta) = run {
                    hyprLog(.debug, .lifecycle, "coalesced: cycleWorkspace n=\(merged) delta=\(delta)")
                }
                self.onAction?(run)
            }
            return nil
        }

        return event
    }

    private func setSuperKeyDown(_ isDown: Bool, released: Bool = false) {
        let wasDown = superKeyDown
        superKeyDown = isDown
        if isDown && !wasDown {
            doubleTap.superDown(at: now())
        } else if !isDown && wasDown {
            if released {
                if doubleTap.superUp(at: now()), doubleTapCapsLock, tilingEnabled {
                    hyprLog(.notice, .hotkey, "double tap — toggling Caps Lock")
                    toggleCapsLock()
                }
            } else {
                doubleTap.reset()
            }
        }
        if isDown && !wasDown {
            hyprLog(.notice, .hotkey, "super ↓")
            if let back = missWatch.superDown(at: now()) {
                hyprLog(.notice, .hotkey, String(format: "super works again after %d missed press(es) over %.1fs",
                                                 back.misses, back.duration))
            }
            DispatchQueue.main.async { [weak self] in
                self?.onSuperKeyDown?()
            }
        } else if !isDown && wasDown {
            hyprLog(.notice, .hotkey, "super ↑")
            DispatchQueue.main.async { [weak self] in
                self?.onSuperKeyUp?()
            }
        }
    }

    private func eventFlags(for event: CGEvent) -> CGEventFlags {
        var flags = event.flags
        if superKeyDown, let nativeFlag = superKey.nativeModifierFlag {
            let sameNativeModifierIsDown = pressedModifierKeyCodes.contains { keyCode in
                SuperKey.isKeyCode(keyCode, sameNativeModifierAs: nativeFlag, excluding: superKey.keyCode)
            }
            if !sameNativeModifierIsDown {
                flags.remove(nativeFlag)
            }
        }
        return flags
    }

    private func reconcileModifierState(with flags: CGEventFlags) {
        guard !pressedModifierKeyCodes.isEmpty else { return }
        let raw = flags.rawValue
        pressedModifierKeyCodes = pressedModifierKeyCodes.filter { code in
            guard let nativeFlag = SuperKey.nativeModifierFlag(for: code) else { return false }
            guard flags.contains(nativeFlag) else { return false }
            if let deviceMask = SuperKey.deviceModifierMask(for: code),
               let siblingKeyCode = SuperKey.siblingModifierKeyCode(for: code),
               let siblingMask = SuperKey.deviceModifierMask(for: siblingKeyCode),
               (raw & (deviceMask | siblingMask)) != 0 {
                return (raw & deviceMask) != 0
            }
            return true
        }
    }

    private func trackModifierState(_ type: CGEventType, _ event: CGEvent, _ keyCode: UInt16) {
        guard type == .flagsChanged,
              let nativeFlag = SuperKey.nativeModifierFlag(for: keyCode),
              let deviceMask = SuperKey.deviceModifierMask(for: keyCode),
              let siblingKeyCode = SuperKey.siblingModifierKeyCode(for: keyCode),
              let siblingDeviceMask = SuperKey.deviceModifierMask(for: siblingKeyCode) else { return }

        let flags = event.flags
        guard flags.contains(nativeFlag) else {
            pressedModifierKeyCodes.remove(keyCode)
            pressedModifierKeyCodes.remove(siblingKeyCode)
            return
        }

        let raw = flags.rawValue
        let pairDeviceMask = deviceMask | siblingDeviceMask
        if (raw & pairDeviceMask) != 0 {
            if (raw & deviceMask) != 0 {
                pressedModifierKeyCodes.insert(keyCode)
            } else {
                pressedModifierKeyCodes.remove(keyCode)
            }
            if (raw & siblingDeviceMask) != 0 {
                pressedModifierKeyCodes.insert(siblingKeyCode)
            } else {
                pressedModifierKeyCodes.remove(siblingKeyCode)
            }
        } else if !pressedModifierKeyCodes.contains(siblingKeyCode) {
            pressedModifierKeyCodes.insert(keyCode)
        } else if pressedModifierKeyCodes.contains(keyCode) {
            pressedModifierKeyCodes.remove(keyCode)
        } else {
            pressedModifierKeyCodes.insert(keyCode)
        }
    }
}

struct SuperDoubleTap {
    static let window: TimeInterval = 0.3

    private var pressStart: TimeInterval?
    private var used = false
    private var lastTapEnd: TimeInterval?

    mutating func superDown(at time: TimeInterval) {
        pressStart = time
        used = false
    }

    mutating func otherKeyDown() {
        used = true
        lastTapEnd = nil
    }

    mutating func superUp(at time: TimeInterval) -> Bool {
        guard let start = pressStart else { return false }
        pressStart = nil
        guard !used, time - start <= Self.window else {
            lastTapEnd = nil
            return false
        }
        if let last = lastTapEnd, start - last <= Self.window {
            lastTapEnd = nil
            return true
        }
        lastTapEnd = time
        return false
    }

    mutating func reset() {
        pressStart = nil
        used = false
        lastTapEnd = nil
    }
}

private func hotkeyCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        let reason = type == .tapDisabledByTimeout ? "timeout" : "user-input"
        hyprLog(.notice, .hotkey, "event tap disabled (\(reason)) — re-enabling and resetting tracked state")
        if let refcon = refcon {
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
            if let tap = mgr.tapForCallback() {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            mgr.resetTrackingAfterTapInterruption()
        }
        return Unmanaged.passRetained(event)
    }

    guard (type == .keyDown || type == .keyUp || type == .flagsChanged), let refcon = refcon else {
        return Unmanaged.passRetained(event)
    }

    let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
    if let passthrough = manager.handleEvent(type, event) {
        return Unmanaged.passRetained(passthrough)
    }
    return nil
}
