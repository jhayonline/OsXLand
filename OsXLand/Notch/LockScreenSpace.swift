import AppKit

/// A window-server space above the lock screen. Windows moved into it stay visible while the
/// screen is locked. macOS has no public API for this, so it goes through SkyLight; if any call
/// is missing the notch keeps its ordinary space and hides with the rest of the desktop.
enum LockScreenSpace {
    static let absoluteLevel: Int32 = 100

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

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

    private static let space: Int32? = {
        guard let calls else { return nil }
        let connection = calls.main()
        let space = calls.create(connection, 1, 0)
        guard space != 0 else {
            hyprLog(.notice, .notch, "lock screen space could not be created")
            return nil
        }
        _ = calls.setLevel(connection, space, absoluteLevel)
        _ = calls.show(connection, [space] as CFArray)
        hyprLog(.notice, .notch, "lock screen space \(space) at level \(absoluteLevel)")
        return space
    }()

    /// Moves the window into the space. Call once per window, after it has a window number.
    static func adopt(_ window: NSWindow) {
        mainThreadOnly()
        guard let calls, let space, window.windowNumber > 0 else { return }
        _ = calls.add(calls.main(), space, [window.windowNumber] as CFArray, 7)
    }
}
