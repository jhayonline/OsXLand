import AppKit

enum LockScreenSpace {
    static let absoluteLevel: Int32 = 100
    static let moveAndRemove: Int32 = 7

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, UnsafeRawPointer?) -> UInt64
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32

    private struct Calls {
        let main: MainConnectionID
        let create: SpaceCreate
        let setLevel: SpaceSetAbsoluteLevel
        let show: ShowSpaces
        let add: AddWindows
    }

    private static let calls: Calls? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let main = dlsym(handle, "SLSMainConnectionID"),
              let create = dlsym(handle, "SLSSpaceCreate"),
              let setLevel = dlsym(handle, "SLSSpaceSetAbsoluteLevel"),
              let show = dlsym(handle, "SLSShowSpaces"),
              let add = dlsym(handle, "SLSSpaceAddWindowsAndRemoveFromSpaces") else {
            hyprLog(.notice, .notch, "lock screen space unavailable: SkyLight calls missing")
            return nil
        }
        return Calls(main: unsafeBitCast(main, to: MainConnectionID.self),
                     create: unsafeBitCast(create, to: SpaceCreate.self),
                     setLevel: unsafeBitCast(setLevel, to: SpaceSetAbsoluteLevel.self),
                     show: unsafeBitCast(show, to: ShowSpaces.self),
                     add: unsafeBitCast(add, to: AddWindows.self))
    }()

    private static let space: UInt64? = {
        guard let calls else { return nil }
        let connection = calls.main()
        let space = calls.create(connection, 1, nil)
        guard space != 0 else {
            hyprLog(.notice, .notch, "lock screen space could not be created")
            return nil
        }
        let level = calls.setLevel(connection, space, absoluteLevel)
        let shown = calls.show(connection, [NSNumber(value: space)] as CFArray)
        hyprLog(.notice, .notch, "lock screen space \(space) at level \(absoluteLevel) (level \(level), show \(shown))")
        return space
    }()

    private static var reported: Set<Int> = []

    static func adopt(_ window: NSWindow) {
        mainThreadOnly()
        guard let calls, let space, window.windowNumber > 0 else { return }
        let result = calls.add(calls.main(), space, [NSNumber(value: window.windowNumber)] as CFArray, moveAndRemove)
        if result != 0 || !reported.contains(window.windowNumber) {
            reported.insert(window.windowNumber)
            hyprLog(.notice, .notch, "window \(window.windowNumber) \(result == 0 ? "moved" : "not moved (\(result))") to the lock screen space")
        }
    }
}
