import Foundation

enum CallApps {
    static let faceTime = "com.apple.FaceTime"

    static let calling: Set<String> = [
        faceTime, "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams",
        "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp",
        "desktop.WhatsApp", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop",
        "com.skype.skype", "Cisco-Systems.Spark", "com.cisco.webexmeetingsapp",
        "com.facebook.archon",
    ]

    static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser",
        "company.thebrowser.Browser", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "app.zen-browser.zen",
    ]

    static let processAliases: [String: String] = ["avconferenced": faceTime]

    static func app(for identifier: String) -> String {
        if let alias = processAliases[identifier] { return alias }
        let known = calling.union(browsers)
        if known.contains(identifier) { return identifier }
        if let owner = known.filter({ identifier.hasPrefix($0 + ".") }).max(by: { $0.count < $1.count }) {
            return owner
        }
        return identifier
    }

    static func isCall(_ app: String) -> Bool {
        calling.contains(app) || browsers.contains(app)
    }

    static func countsAsMicUser(_ identifier: String, isApp: Bool) -> Bool {
        isApp || processAliases[identifier] != nil || isCall(app(for: identifier))
    }
}

struct DeviceUse: Equatable {
    var camera = false
    var micApps: Set<String> = []
}

struct DeviceUseTracker: Equatable {
    private(set) var state = DeviceUse()
    private(set) var micSince: [String: Date] = [:]
    private(set) var cameraSince: Date?
    private var pending: DeviceUse?
    private var pendingSince: Date?

    @discardableResult
    mutating func sample(_ raw: DeviceUse, at now: Date) -> Bool {
        guard raw != state else {
            pending = nil
            pendingSince = nil
            return false
        }
        guard raw == pending, let first = pendingSince else {
            pending = raw
            pendingSince = now
            return false
        }
        for app in raw.micApps where !state.micApps.contains(app) { micSince[app] = first }
        for app in state.micApps where !raw.micApps.contains(app) { micSince[app] = nil }
        if raw.camera, !state.camera { cameraSince = first }
        if !raw.camera { cameraSince = nil }
        state = raw
        pending = nil
        pendingSince = nil
        return true
    }
}

struct NotchActivityFeatures: Equatable {
    var recording = true
    var calls = true
    var camera = true
    var microphone = true
    var timer = true
    var downloads = true
}

enum NotchActivity: Equatable {
    case recording(since: Date)
    case call(app: String, since: Date, camera: Bool)
    case devices(camera: Bool, microphone: Bool, app: String?)
    case timer(NotchTimerState)
    case download(DownloadSummary)

    var needsWideEars: Bool {
        if case .devices(let camera, let microphone, _) = self { return camera && microphone }
        return true
    }

    static func stack(recordingSince: Date?, devices: DeviceUseTracker, timer: NotchTimerState? = nil,
                      downloads: DownloadSummary? = nil, features: NotchActivityFeatures) -> [NotchActivity] {
        var stack: [NotchActivity] = []
        if features.recording, let since = recordingSince { stack.append(.recording(since: since)) }
        let use = devices.state
        let call = features.calls
            ? devices.micSince.filter({ CallApps.isCall($0.key) }).min(by: { ($0.value, $0.key) < ($1.value, $1.key) })
            : nil
        if let call {
            stack.append(.call(app: call.key, since: call.value, camera: use.camera))
        } else {
            let camera = features.camera && use.camera
            let microphone = features.microphone && !use.micApps.isEmpty
            if camera || microphone {
                stack.append(.devices(camera: camera, microphone: microphone,
                                      app: microphone ? use.micApps.sorted().first : nil))
            }
        }
        if features.timer, let timer { stack.append(.timer(timer)) }
        if features.downloads, let downloads { stack.append(.download(downloads)) }
        return stack
    }

    static func resolve(recordingSince: Date?, devices: DeviceUseTracker, timer: NotchTimerState? = nil,
                        downloads: DownloadSummary? = nil, features: NotchActivityFeatures) -> NotchActivity? {
        stack(recordingSince: recordingSince, devices: devices, timer: timer, downloads: downloads,
              features: features).first
    }
}
