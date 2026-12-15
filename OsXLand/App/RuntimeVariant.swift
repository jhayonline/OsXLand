import Foundation

enum WelcomeMode {
    case onboarding
    case whatsNew
}

enum RuntimeVariant {
    static let releaseBundleIdentifier = "com.jhayonline.OsXLand"

    #if OSXLAND_DEBUG_VARIANT
    static let isDebugApp = true
    #else
    static let isDebugApp = false
    #endif

    static func inheritedBool(forKey key: String,
                              standard: UserDefaults = .standard,
                              releaseDomain: [String: Any]? = nil,
                              debugApp: Bool = isDebugApp) -> Bool {
        if let local = standard.object(forKey: key) as? Bool {
            return local
        }
        guard debugApp else { return false }
        let release = releaseDomain
            ?? standard.persistentDomain(forName: releaseBundleIdentifier)
        return release?[key] as? Bool ?? false
    }

    static let updatesManagedByNix = isNixInstall(bundlePath: Bundle.main.bundlePath)

    static let updatesManagedExternallyKey = "OsXLandUpdatesManagedExternally"

    static let updatesManagedExternally = updatesManagedExternally(nixInstall: updatesManagedByNix)

    static func updatesManagedExternally(nixInstall: Bool,
                                         defaults: UserDefaults = .standard) -> Bool {
        nixInstall || defaults.bool(forKey: updatesManagedExternallyKey)
    }

    static func isNixInstall(bundlePath: String) -> Bool {
        let folders = URL(fileURLWithPath: bundlePath).deletingLastPathComponent().pathComponents
        return bundlePath.hasPrefix("/nix/store/")
            || folders.contains("Nix Apps") || folders.contains("Home Manager Apps")
    }

    static func alreadyOnboarded(hasSeenOnboarding: Bool,
                                 lastVersion: String?,
                                 hadConfigFile: Bool) -> Bool {
        hasSeenOnboarding || lastVersion != nil || hadConfigFile
    }

    static func looksLikeFreshInstall(standard: UserDefaults = .standard,
                                      debugApp: Bool = isDebugApp) -> Bool {
        !inheritedBool(forKey: "hasSeenOnboarding", standard: standard, debugApp: debugApp)
            && standard.string(forKey: "lastSeenVersion") == nil
    }

    static func shouldShowWelcome(alreadyOnboarded: Bool,
                                  lastVersion: String?,
                                  currentVersion: String?,
                                  debugApp: Bool = isDebugApp) -> WelcomeMode? {
        if !alreadyOnboarded { return .onboarding }
        if debugApp { return nil }
        guard let lastVersion, let currentVersion else { return .whatsNew }
        if UpdateChannel.baseVersion(lastVersion) != UpdateChannel.baseVersion(currentVersion) { return .whatsNew }
        return nil
    }
}
