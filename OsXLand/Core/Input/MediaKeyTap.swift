import Cocoa

final class MediaKeyTap {
    struct Handles: Equatable {
        var volume = false
        var brightness = false
    }

    var onKey: (MediaKey, Bool) -> Void = { _, _ in }

    private let lock = NSLock()
    private var handles = Handles()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var source: CFRunLoopSource?

    static let systemDefined: UInt32 = 14
    static let auxKeySubtype: Int16 = 8

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return tap != nil
    }

    func update(_ next: Handles) {
        lock.lock()
        handles = next
        lock.unlock()
    }

    func start() {
        guard !isRunning else { return }
        let mask: CGEventMask = 1 << CGEventMask(Self.systemDefined)
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: mediaKeyCallback, userInfo: refcon) else {
            hyprLog(.notice, .notch, "media key tap could not be created; macOS keeps the volume and brightness keys")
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
        thread.name = "OsXLand.MediaKeyTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        hyprLog(.notice, .notch, "media key tap on")
    }

    func stop() {
        lock.lock()
        let tap = self.tap, runLoop = self.runLoop, source = self.source
        self.tap = nil
        self.runLoop = nil
        self.source = nil
        lock.unlock()
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoop, let source {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFRunLoopStop(runLoop)
        }
        CFMachPortInvalidate(tap)
        hyprLog(.notice, .notch, "media key tap off")
    }

    fileprivate func reenable() {
        lock.lock()
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate func take(_ event: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == Self.auxKeySubtype,
              let decoded = MediaKey.decode(data1: ns.data1) else { return false }
        let flags = ns.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.option) && !flags.contains(.shift) { return false }
        lock.lock()
        let handles = self.handles
        lock.unlock()
        guard decoded.key.isVolume ? handles.volume : handles.brightness else { return false }
        if decoded.down {
            let fine = flags.contains(.option) && flags.contains(.shift)
            let key = decoded.key
            DispatchQueue.main.async { [weak self] in self?.onKey(key, fine) }
        }
        return true
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        tap.reenable()
    default:
        if type.rawValue == MediaKeyTap.systemDefined, tap.take(event) { return nil }
    }
    return Unmanaged.passUnretained(event)
}
