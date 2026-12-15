import Foundation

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

    static func looksLikeFreshInstall(standard: UserDefaults = .standard,
                                      debugApp: Bool = isDebugApp) -> Bool {
        !inheritedBool(forKey: "hasSeenOnboarding", standard: standard, debugApp: debugApp)
            && standard.string(forKey: "lastSeenVersion") == nil
    }
}
