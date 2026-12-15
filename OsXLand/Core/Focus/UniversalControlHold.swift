import CoreGraphics
import Foundation

struct UniversalControlHold {
    static let bundleID = "com.apple.universalcontrol"
    static func inputStateName(uid: uid_t = getuid()) -> String {
        "user.uid.\(uid).com.apple.universalcontrol.inputstate"
    }
    static let keyboardAway: UInt64 = 0x1
    static let pointerAway: UInt64 = 0x2

    enum Change: Equatable {
        case none
        case tookKeyboard
        case handedBack(pointerBackFor: TimeInterval?, byClick: Bool, deferred: CGWindowID?)
    }

    var standInBundleID: String?

    private(set) var inputState: UInt64 = 0
    private(set) var inputStateLive = false
    private(set) var frontmost = false
    private(set) var tookAt: TimeInterval?
    private(set) var pointerBackAt: TimeInterval?
    private(set) var deferredWindowID: CGWindowID?
    private var lastPressAt: TimeInterval?

    var holdsKeyboard: Bool {
        inputStateLive ? inputState & Self.keyboardAway != 0 : frontmost
    }

    mutating func inputStateChanged(_ state: UInt64, at now: TimeInterval) -> Change {
        let held = holdsKeyboard
        inputState = state
        if state != 0 { inputStateLive = true }
        if holdsKeyboard, state & Self.pointerAway == 0, pointerBackAt == nil, held {
            pointerBackAt = now
        }
        return transition(from: held, at: now)
    }

    mutating func activated(bundleID: String?, at now: TimeInterval) -> Change {
        let held = holdsKeyboard
        frontmost = bundleID != nil
            && (bundleID == Self.bundleID || bundleID == standInBundleID)
        return transition(from: held, at: now)
    }

    mutating func pointerMoved(at now: TimeInterval) -> Bool {
        guard holdsKeyboard, pointerBackAt == nil else { return false }
        pointerBackAt = now
        return true
    }

    mutating func notePress(at now: TimeInterval) {
        lastPressAt = now
    }

    enum HoverFocus: Equatable {
        case front
        case visualOnly
    }

    mutating func hoverFocus(_ windowID: CGWindowID) -> HoverFocus {
        guard holdsKeyboard else { return .front }
        deferredWindowID = windowID
        return .visualOnly
    }

    enum FollowUp: Equatable {
        case leaveToClick
        case refocus
        case frontDeferred
        case keepKeyboardPick
        case hoverTookOver
    }

    static func followUp(byClick: Bool, pressedSince: Bool, buttonDown: Bool,
                         deferred: CGWindowID?, keyboardActionJustRan: Bool,
                         hoverFrontedSince: Bool = false) -> FollowUp {
        if byClick || pressedSince || buttonDown { return .leaveToClick }
        if keyboardActionJustRan { return .keepKeyboardPick }
        if hoverFrontedSince { return .hoverTookOver }
        return deferred == nil ? .refocus : .frontDeferred
    }

    func pressed(since time: TimeInterval) -> Bool {
        guard let press = lastPressAt else { return false }
        return press >= time
    }

    private mutating func transition(from held: Bool, at now: TimeInterval) -> Change {
        switch (held, holdsKeyboard) {
        case (false, true):
            tookAt = now
            pointerBackAt = nil
            deferredWindowID = nil
            return .tookKeyboard
        case (true, false):
            let since = pointerBackAt ?? tookAt ?? now
            let change = Change.handedBack(pointerBackFor: pointerBackAt.map { now - $0 },
                                           byClick: pressed(since: since), deferred: deferredWindowID)
            tookAt = nil
            pointerBackAt = nil
            deferredWindowID = nil
            return change
        default:
            return .none
        }
    }
}
