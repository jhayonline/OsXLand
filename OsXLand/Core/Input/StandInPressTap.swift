import Cocoa

final class StandInPressTap {
    struct Zone: Equatable {
        let tileID: CGWindowID
        let tileFrame: CGRect
        let panels: [CGWindowID: Int]
        var floaterIDs: Set<CGWindowID> { Set(panels.keys) }
    }

    var onPress: (CGWindowID, Set<CGWindowID>, [Int]) -> Void = { _, _, _ in }

    private let lock = NSLock()
    private var zones: [Zone] = []
    private var floaterIDs: Set<CGWindowID> = []
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var source: CFRunLoopSource?

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return tap != nil
    }

    func update(zones: [Zone], floaterIDs: Set<CGWindowID>) {
        lock.lock()
        self.zones = zones
        self.floaterIDs = floaterIDs
        lock.unlock()
    }

    func start() {
        guard !isRunning else { return }
        let mask: CGEventMask = 1 << CGEventType.leftMouseDown.rawValue
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: standInPressCallback, userInfo: refcon) else {
            hyprLog(.notice, .floating, "stand-in mouse-down tap could not be created")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        lock.lock()
        self.tap = tap
        self.source = source
        lock.unlock()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.lock.lock()
            self?.runLoop = CFRunLoopGetCurrent()
            self?.lock.unlock()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "OsXLand.StandInPressTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        hyprLog(.notice, .floating, "stand-in mouse-down tap on")
    }

    func stop() {
        lock.lock()
        let tap = self.tap, runLoop = self.runLoop, source = self.source
        self.tap = nil
        self.runLoop = nil
        self.source = nil
        zones = []
        lock.unlock()
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoop, let source {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFRunLoopStop(runLoop)
        }
        CFMachPortInvalidate(tap)
        hyprLog(.notice, .floating, "stand-in mouse-down tap off")
    }

    fileprivate func reenable() {
        lock.lock()
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate func handle(_ event: CGEvent) {
        guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
        let point = event.location
        lock.lock()
        let candidates = zones.filter { $0.tileFrame.contains(point) }
        let floaters = floaterIDs
        lock.unlock()
        guard !candidates.isEmpty, let windows = WindowStacking.onScreen() else { return }
        guard case .window(let hit) = WindowStacking.hitTest(point, in: windows, frontmostPID: nil,
                                                             ownPID: getpid(), managedFloaters: floaters),
              let zone = candidates.first(where: { $0.tileID == hit }) else { return }
        let live = Self.livePanels(zone, in: windows)
        guard !live.isEmpty else { return }
        for number in live.values { Self.setAlpha(number, 1) }
        DispatchQueue.main.async { [weak self] in
            self?.onPress(zone.tileID, Set(live.keys), Array(live.values))
        }
    }

    static func livePanels(_ zone: Zone, in windows: [StackedWindow]) -> [CGWindowID: Int] {
        zone.panels.filter { id, _ in
            FloaterStandInPlan.standInBlock(id, floating: zone.floaterIDs, hidden: [], excluded: [],
                                            in: windows) == nil
        }
    }

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SetWindowAlpha = @convention(c) (Int32, UInt32, Float) -> Int32

    private static let calls: (MainConnectionID, SetWindowAlpha)? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let main = dlsym(handle, "SLSMainConnectionID"),
              let alpha = dlsym(handle, "SLSSetWindowAlpha") else { return nil }
        return (unsafeBitCast(main, to: MainConnectionID.self), unsafeBitCast(alpha, to: SetWindowAlpha.self))
    }()

    static func setAlpha(_ windowNumber: Int, _ alpha: Float) {
        guard let (main, setAlpha) = calls, windowNumber > 0 else { return }
        _ = setAlpha(main(), UInt32(windowNumber), alpha)
    }
}

private func standInPressCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<StandInPressTap>.fromOpaque(refcon).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        tap.reenable()
    case .leftMouseDown:
        tap.handle(event)
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
