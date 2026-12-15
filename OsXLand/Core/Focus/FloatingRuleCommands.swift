import Cocoa
import Combine

struct FocusedWindowRuleInfo: Equatable {
    let windowID: CGWindowID
    let appName: String
    let bundleID: String
    let title: String
    let currentRule: String?
    let appFloats: Bool
    let appTiles: Bool
    let isFloating: Bool
}

final class FloatingRuleCommands {
    private let config: UserConfig

    var window: (CGWindowID) -> HyprWindow? = { _ in nil }
    var isFloating: (CGWindowID) -> Bool = { _ in false }
    var refuse: (HyprWindow, String) -> Void = { _, _ in }
    var clearManualChoice: (CGWindowID) -> Void = { _ in }
    var bundleID: (HyprWindow) -> String? = {
        $0.bundleID ?? NSRunningApplication(processIdentifier: $0.ownerPID)?.bundleIdentifier
    }
    var appName: (HyprWindow) -> String? = {
        NSRunningApplication(processIdentifier: $0.ownerPID)?.localizedName
    }
    var title: (HyprWindow) -> String? = { $0.title }
    var isSizeSettable: (HyprWindow) -> Bool? = { $0.isResizable }

    static let noRuleMessage = "No rule covers this window"
    static let cannotTileMessage = "This window cannot be tiled"
    static let quickLookMessage = "Quick Look previews stay floating"
    static let goneMessage = "That window is gone"

    init(config: UserConfig) {
        self.config = config
    }

    func info(for id: CGWindowID) -> FocusedWindowRuleInfo? {
        guard let window = window(id), !window.isQuickLookPanel,
              let bundleID = bundleID(window) else { return nil }
        let windowTitle = title(window) ?? ""
        let verdict = window.floatingVerdict(config.floatingRuleBook, bundleID: bundleID,
                                             title: { _ in windowTitle })
        return FocusedWindowRuleInfo(
            windowID: id,
            appName: appName(window) ?? bundleID,
            bundleID: bundleID,
            title: windowTitle,
            currentRule: verdict.map(Self.describe),
            appFloats: config.excludedBundleIDs.contains(bundleID),
            appTiles: config.floatingRules.contains { $0.bundleID == bundleID && $0.match == nil && $0.action == .tile },
            isFloating: isFloating(id))
    }

    func setAppRule(_ id: CGWindowID, action: FloatingRule.Action) {
        guard let window = live(id), let bundleID = bundleID(window) else { return }
        if action == .tile, isSizeSettable(window) == false {
            refuse(window, Self.cannotTileMessage)
            hyprLog(.notice, .floating, "rule refused: tile for \(id), which is not resizable")
            return
        }
        clearManualChoice(id)
        config.addFloatingRule(FloatingRule(bundleID: bundleID, action: action))
        hyprLog(.notice, .floating, "rule added: \(action.rawValue) \(bundleID) all windows, for \(id)")
    }

    func setTitleRule(_ id: CGWindowID, match: FloatingRule.Match, action: FloatingRule.Action) {
        guard let window = live(id), let bundleID = bundleID(window) else { return }
        if action == .tile, isSizeSettable(window) == false {
            refuse(window, Self.cannotTileMessage)
            hyprLog(.notice, .floating, "rule refused: tile for \(id), which is not resizable")
            return
        }
        let rule = FloatingRule(bundleID: bundleID, action: action, match: match)
        clearManualChoice(id)
        config.addFloatingRule(rule)
        hyprLog(.notice, .floating, "rule added: \(action.rawValue) \(bundleID) \(rule.matchDescription), for \(id)")
    }

    func forget(_ id: CGWindowID) {
        guard let window = live(id), let bundleID = bundleID(window) else { return }
        guard let verdict = window.floatingVerdict(config.floatingRuleBook, bundleID: bundleID,
                                                   title: title) else {
            refuse(window, Self.noRuleMessage)
            hyprLog(.notice, .floating, "rule forget: no rule covers \(id)")
            return
        }
        clearManualChoice(id)
        config.removeFloatingRule(decidedBy: verdict, bundleID: bundleID)
        hyprLog(.notice, .floating, "rule removed: \(bundleID) "
                + (verdict.rule.map { "\($0.action.rawValue) \($0.matchDescription)" } ?? "Never tile")
                + ", for \(id)")
    }

    private func live(_ id: CGWindowID) -> HyprWindow? {
        guard let window = window(id) else {
            hyprLog(.notice, .floating, "rule edit for \(id) dropped: the window is gone")
            return nil
        }
        if window.isQuickLookPanel {
            refuse(window, Self.quickLookMessage)
            hyprLog(.notice, .floating, "rule edit refused: \(id) is a quick look preview")
            return nil
        }
        return window
    }

    static func describe(_ verdict: FloatingRuleVerdict) -> String {
        guard let rule = verdict.rule else { return "Never tile: all windows" }
        let action = rule.action == .float ? "Always float" : "Always tile"
        return "\(action): \(rule.matchDescription.lowercasedFirst)"
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

extension HyprWindow {
    func floatingVerdict(_ book: FloatingRuleBook, bundleID: String?,
                         title: @escaping (HyprWindow) -> String?) -> FloatingRuleVerdict? {
        book.verdict(bundleID: bundleID, title: { title(self) })
    }
}

final class FloatingRuleSync {
    private var subscriptions: [AnyCancellable] = []

    init(config: UserConfig,
         schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         applyLocalEdit: @escaping () -> Void,
         rebase: @escaping () -> Void) {
        subscriptions = [
            config.floatingRulesEdited.sink { schedule(applyLocalEdit) },
            config.floatingRulesReloaded.sink { schedule(rebase) },
        ]
    }

    static func windowsToReapply(cached: [HyprWindow], walked: [HyprWindow],
                                 known: Set<CGWindowID>) -> [HyprWindow] {
        var byID: [CGWindowID: HyprWindow] = [:]
        for window in cached + walked where known.contains(window.windowID) {
            byID[window.windowID] = window
        }
        return byID.keys.sorted().compactMap { byID[$0] }
    }
}
