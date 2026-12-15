import Foundation

struct ExperimentalFeature: Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let icon: String
    let introducedIn: String

    var defaultsKey: String { "OsXLandExperimental." + id }

    var tag: String { "New in " + introducedIn }

    static let all: [ExperimentalFeature] = []
}

final class ExperimentalSettings: ObservableObject {
    static let shared = ExperimentalSettings()

    let features: [ExperimentalFeature]
    let runningVersion: String
    private let defaults: UserDefaults

    init(features: [ExperimentalFeature] = ExperimentalFeature.all,
         defaults: UserDefaults = .standard,
         runningVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") {
        self.features = features
        self.defaults = defaults
        self.runningVersion = runningVersion
    }

    func isOn(_ feature: ExperimentalFeature) -> Bool {
        defaults.object(forKey: feature.defaultsKey) as? Bool
            ?? Self.defaultIsOn(feature, runningVersion: runningVersion)
    }

    func set(_ feature: ExperimentalFeature, on: Bool) {
        objectWillChange.send()
        defaults.set(on, forKey: feature.defaultsKey)
        hyprLog(.notice, .lifecycle, "experimental: \(feature.id) \(on ? "on" : "off")")
    }

    static func defaultIsOn(_ feature: ExperimentalFeature, runningVersion: String) -> Bool {
        if UpdateChannel.isBeta(runningVersion) { return true }
        guard let running = minorVersion(of: runningVersion),
              let introduced = minorVersion(of: feature.introducedIn) else { return false }
        return running > introduced
    }

    static func minorVersion(of version: String) -> (Int, Int)? {
        let parts = UpdateChannel.baseVersion(version).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        return (major, minor)
    }
}
