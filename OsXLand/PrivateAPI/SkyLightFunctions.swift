import Cocoa

@_silgen_name("_SLPSSetFrontProcessWithOptions") @discardableResult
func _SLPSSetFrontProcessWithOptions(_ psn: inout ProcessSerialNumber, _ wid: UInt32, _ mode: UInt32) -> CGError

@_silgen_name("SLPSPostEventRecordTo") @discardableResult
func SLPSPostEventRecordTo(_ psn: inout ProcessSerialNumber, _ bytes: inout UInt8) -> CGError

@_silgen_name("GetProcessForPID") @discardableResult
func GetProcessForPID(_ pid: pid_t, _ psn: inout ProcessSerialNumber) -> OSStatus

struct DeclaredSizeLimits: Equatable {
    let min: CGSize
    let max: CGSize
    let preferred: CGSize

    var logText: String {
        "min=\(Self.text(min)) max=\(Self.text(max)) pref=\(Self.text(preferred))"
    }

    static func text(_ size: CGSize) -> String {
        String(format: "%gx%g", Double(size.width), Double(size.height))
    }

    static func isEmpty(_ limits: DeclaredSizeLimits?) -> Bool {
        guard let limits else { return true }
        return limits.min.width <= 1 && limits.min.height <= 1
    }

    var isFixedSize: Bool {
        min.width > 1 && min.height > 1
            && abs(max.width - min.width) < 1 && abs(max.height - min.height) < 1
    }

    enum Verdict: String {
        case match, declaredLow, declaredHigh, undeclared, unreadable
    }

    static func verdict(declared: DeclaredSizeLimits?, enforced: CGSize,
                        widthRefused: Bool, heightRefused: Bool) -> Verdict {
        guard let declared else { return .unreadable }
        let both = !widthRefused && !heightRefused
        var axes: [(declared: CGFloat, enforced: CGFloat)] = []
        if widthRefused || both { axes.append((declared.min.width, enforced.width)) }
        if heightRefused || both { axes.append((declared.min.height, enforced.height)) }
        let verdicts: [Verdict] = axes.map { axis in
            if axis.declared <= 1 { return .undeclared }
            if axis.declared > axis.enforced + 1 { return .declaredHigh }
            if axis.declared < axis.enforced - 1 { return .declaredLow }
            return .match
        }
        for verdict in [Verdict.declaredHigh, .declaredLow, .undeclared] where verdicts.contains(verdict) {
            return verdict
        }
        return .match
    }

    static func read(_ windowID: CGWindowID) -> DeclaredSizeLimits? {
        guard let calls = SkyLightConstraintCalls.shared else { return nil }
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let query = calls.queryWindows(calls.mainConnectionID(),
                                             Unmanaged.passUnretained(ids).toOpaque(), 1) else { return nil }
        defer { Unmanaged<CFTypeRef>.fromOpaque(query).release() }
        guard let iterator = calls.copyWindows(query) else { return nil }
        defer { Unmanaged<CFTypeRef>.fromOpaque(iterator).release() }
        guard calls.advance(iterator) else { return nil }
        var min = CGSize.zero, max = CGSize.zero, preferred = CGSize.zero
        calls.getConstraints(iterator, &min, &max, &preferred)
        return DeclaredSizeLimits(min: min, max: max, preferred: preferred)
    }
}

private struct SkyLightConstraintCalls {
    typealias MainConnectionID = @convention(c) () -> Int32
    typealias QueryWindows = @convention(c) (Int32, UnsafeRawPointer, Int32) -> UnsafeRawPointer?
    typealias CopyWindows = @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer?
    typealias Advance = @convention(c) (UnsafeRawPointer) -> Bool
    typealias GetConstraints = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<CGSize>,
                                               UnsafeMutablePointer<CGSize>,
                                               UnsafeMutablePointer<CGSize>) -> Void

    let mainConnectionID: MainConnectionID
    let queryWindows: QueryWindows
    let copyWindows: CopyWindows
    let advance: Advance
    let getConstraints: GetConstraints

    static let shared: SkyLightConstraintCalls? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        func symbol<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let main = symbol("SLSMainConnectionID", as: MainConnectionID.self),
              let query = symbol("SLSWindowQueryWindows", as: QueryWindows.self),
              let copy = symbol("SLSWindowQueryResultCopyWindows", as: CopyWindows.self),
              let advance = symbol("SLSWindowIteratorAdvance", as: Advance.self),
              let constraints = symbol("SLSWindowIteratorGetConstraints", as: GetConstraints.self) else {
            hyprLog(.notice, .tiling, "declared limits: SkyLight constraint calls unavailable")
            return nil
        }
        return SkyLightConstraintCalls(mainConnectionID: main, queryWindows: query, copyWindows: copy,
                                       advance: advance, getConstraints: constraints)
    }()
}

enum OffSpaceStanding: Equatable {
    case behindFullScreen
    case onOtherDesktop
    case onHiddenFullScreen
}

struct SpaceAnswers: Equatable {
    var offSpace: [CGWindowID: OffSpaceStanding] = [:]
    var answered: Set<CGWindowID> = []
}

enum WindowSpaces {
    struct Display: Equatable {
        let current: UInt64
        let currentIsFullScreen: Bool
        let spaces: Set<UInt64>
        var fullScreenSpaces: Set<UInt64> = []
    }

    static let fullScreenSpaceType = 4

    static func standing(windowSpaces: [UInt64], displays: [Display]) -> OffSpaceStanding? {
        guard !windowSpaces.isEmpty else { return nil }
        let current = Set(displays.map(\.current))
        guard current.isDisjoint(with: windowSpaces) else { return nil }
        guard let display = displays.first(where: { !$0.spaces.isDisjoint(with: windowSpaces) }) else { return nil }
        if Set(windowSpaces).isSubset(of: display.fullScreenSpaces) { return .onHiddenFullScreen }
        return display.currentIsFullScreen ? .behindFullScreen : .onOtherDesktop
    }

    static func answers(_ ids: Set<CGWindowID>) -> SpaceAnswers {
        guard !ids.isEmpty, let calls = SkyLightSpaceCalls.shared else { return SpaceAnswers() }
        let cid = calls.mainConnectionID()
        guard let raw = calls.copyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]]
        else { return SpaceAnswers() }
        let displays = raw.compactMap(display(from:))
        guard !displays.isEmpty, displays.count == raw.count else { return SpaceAnswers() }
        var result = SpaceAnswers()
        for id in ids {
            let list = [NSNumber(value: id)] as CFArray
            guard let spaces = calls.copySpacesForWindows(cid, 0x7, list)?.takeRetainedValue() as? [NSNumber]
            else { continue }
            result.answered.insert(id)
            if let standing = standing(windowSpaces: spaces.map(\.uint64Value), displays: displays) {
                result.offSpace[id] = standing
            }
        }
        return result
    }

    static func onShownFullScreenSpace(_ ids: Set<CGWindowID>) -> Set<CGWindowID> {
        guard !ids.isEmpty, let calls = SkyLightSpaceCalls.shared else { return [] }
        let cid = calls.mainConnectionID()
        guard let raw = calls.copyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        let shown = Set(raw.compactMap(display(from:)).filter(\.currentIsFullScreen).map(\.current))
        guard !shown.isEmpty else { return [] }
        return ids.filter { id in
            let list = [NSNumber(value: id)] as CFArray
            guard let spaces = calls.copySpacesForWindows(cid, 0x7, list)?.takeRetainedValue() as? [NSNumber]
            else { return false }
            return !shown.isDisjoint(with: spaces.map(\.uint64Value))
        }
    }

    private static func display(from entry: [String: Any]) -> Display? {
        guard let current = entry["Current Space"] as? [String: Any],
              let currentID = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value else { return nil }
        let entries = entry["Spaces"] as? [[String: Any]] ?? []
        let spaces = entries.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }
        let fullScreen = entries.filter { ($0["type"] as? NSNumber)?.intValue == fullScreenSpaceType }
            .compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }
        let type = (current["type"] as? NSNumber)?.intValue
        return Display(current: currentID, currentIsFullScreen: type == fullScreenSpaceType,
                       spaces: Set(spaces).union([currentID]),
                       fullScreenSpaces: Set(fullScreen).union(type == fullScreenSpaceType ? [currentID] : []))
    }
}

private struct SkyLightSpaceCalls {
    typealias MainConnectionID = @convention(c) () -> Int32
    typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    let mainConnectionID: MainConnectionID
    let copyManagedDisplaySpaces: CopyManagedDisplaySpaces
    let copySpacesForWindows: CopySpacesForWindows

    static let shared: SkyLightSpaceCalls? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        func symbol<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let main = symbol("SLSMainConnectionID", as: MainConnectionID.self),
              let displays = symbol("SLSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpaces.self),
              let spaces = symbol("SLSCopySpacesForWindows", as: CopySpacesForWindows.self) else {
            hyprLog(.notice, .discovery, "window spaces: SkyLight Space calls unavailable")
            return nil
        }
        return SkyLightSpaceCalls(mainConnectionID: main, copyManagedDisplaySpaces: displays,
                                  copySpacesForWindows: spaces)
    }()
}
