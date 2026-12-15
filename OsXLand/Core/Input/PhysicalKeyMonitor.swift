import Foundation
import IOKit.hid

struct PhysicalKeyHoldState: Equatable {
    private(set) var holders: Set<UInt> = []

    var isHeld: Bool { !holders.isEmpty }

    @discardableResult
    mutating func keyChanged(device: UInt, isDown: Bool) -> Bool {
        let wasHeld = isHeld
        if isDown {
            holders.insert(device)
        } else {
            holders.remove(device)
        }
        return wasHeld && !isHeld
    }

    @discardableResult
    mutating func deviceRemoved(_ device: UInt) -> Bool {
        keyChanged(device: device, isDown: false)
    }

    mutating func reset() {
        holders.removeAll()
    }
}

protocol PhysicalCapsLockReading: AnyObject {
    var isActive: Bool { get }
    var isCapsLockDown: Bool { get }
    var onRelease: (() -> Void)? { get set }
    var onPress: (() -> Void)? { get set }
    @discardableResult func start(on runLoop: CFRunLoop) -> IOReturn
    func stop()
    func reset()
}

final class PhysicalKeyMonitor: PhysicalCapsLockReading {
    static let capsLockUsage = UInt32(kHIDUsage_KeyboardCapsLock)

    static var hasAccess: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static var accessDescription: String {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return "granted"
        case kIOHIDAccessTypeDenied: return "denied"
        default: return "unknown"
        }
    }

    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var runLoop: CFRunLoop?
    private var hold = PhysicalKeyHoldState()

    var onRelease: (() -> Void)?
    var onPress: (() -> Void)?

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return manager != nil
    }

    var isCapsLockDown: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hold.isHeld
    }

    @discardableResult
    func start(on runLoop: CFRunLoop) -> IOReturn {
        guard !isActive else { return kIOReturnSuccess }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let devices: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ]
        IOHIDManagerSetDeviceMatching(mgr, devices as CFDictionary)
        let values: [String: Any] = [
            kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad,
            kIOHIDElementUsageKey: Self.capsLockUsage,
        ]
        IOHIDManagerSetInputValueMatching(mgr, values as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(mgr, physicalKeyValueCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, physicalKeyRemovalCallback, context)
        IOHIDManagerScheduleWithRunLoop(mgr, runLoop, CFRunLoopMode.defaultMode.rawValue)

        let result = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(mgr, runLoop, CFRunLoopMode.defaultMode.rawValue)
            return result
        }
        lock.lock()
        manager = mgr
        self.runLoop = runLoop
        hold.reset()
        lock.unlock()
        return result
    }

    func stop() {
        lock.lock()
        let mgr = manager
        let rl = runLoop
        manager = nil
        runLoop = nil
        hold.reset()
        lock.unlock()
        guard let mgr else { return }
        if let rl {
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
        }
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func reset() {
        lock.lock()
        hold.reset()
        lock.unlock()
    }

    fileprivate func handle(value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad),
              IOHIDElementGetUsage(element) == Self.capsLockUsage else { return }
        let device = UInt(bitPattern: Unmanaged.passUnretained(IOHIDElementGetDevice(element)).toOpaque())
        let isDown = IOHIDValueGetIntegerValue(value) != 0

        lock.lock()
        let active = manager != nil
        let released = active && hold.keyChanged(device: device, isDown: isDown)
        let held = hold.isHeld
        lock.unlock()
        guard active else { return }

        hyprLog(.debug, .hotkey, "physical Caps Lock \(isDown ? "down" : "up") (held=\(held))")
        if isDown {
            onPress?()
        }
        if released {
            onRelease?()
        }
    }

    fileprivate func handleRemoval(device: IOHIDDevice) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
        lock.lock()
        let released = hold.deviceRemoved(key)
        lock.unlock()
        if released {
            hyprLog(.notice, .hotkey, "keyboard holding Caps Lock was removed — treating it as released")
            onRelease?()
        }
    }
}

private func physicalKeyValueCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    value: IOHIDValue
) {
    guard let context else { return }
    Unmanaged<PhysicalKeyMonitor>.fromOpaque(context).takeUnretainedValue().handle(value: value)
}

private func physicalKeyRemovalCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    Unmanaged<PhysicalKeyMonitor>.fromOpaque(context).takeUnretainedValue().handleRemoval(device: device)
}
