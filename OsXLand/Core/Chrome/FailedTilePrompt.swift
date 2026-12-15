import Foundation

struct FailedTilePromptPolicy {
    static let defaultsKey = "FailedTilePromptedApps"
    let defaults: UserDefaults

    func shouldPrompt(bundleID: String?, isFloating: Bool, coveredByRule: Bool,
                      hasManualChoice: Bool) -> Bool {
        guard let bundleID, !bundleID.isEmpty, isFloating, !coveredByRule, !hasManualChoice else { return false }
        return !asked.contains(bundleID)
    }

    func markAsked(_ bundleID: String) {
        defaults.set(Array(asked.union([bundleID])).sorted(), forKey: Self.defaultsKey)
    }

    private var asked: Set<String> {
        Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    static func message(appName: String, bundleID: String) -> String {
        "\(appName) couldn't tile. To float it always, add to rules: floating: [{ app: \"\(bundleID)\" }]"
    }
}
