import AppKit
import CoreServices
import SwiftUI
import os

final class XenithConfigCoordinator {
    static let shared = XenithConfigCoordinator()

    private let loader: XenithConfigLoader
    private let queue = DispatchQueue(label: "com.jhayonline.OsXLand.xenith")
    private let notice = ConfigNoticeController()
    private var stream: FSEventStreamRef?
    private var pending = false
    private var running = false
    private weak var config: UserConfig?
    private static let log = Logger(subsystem: "com.jhayonline.OsXLand", category: "xenith")

    private(set) var lastOutcome: XenithConfigOutcome?
    private var waiters: [(XenithConfigOutcome) -> Void] = []

    init(loader: XenithConfigLoader = XenithConfigLoader()) {
        self.loader = loader
    }

    func start(config: UserConfig) {
        mainThreadOnly()
        self.config = config
        watch()
        reload()
    }

    var configDirectory: URL { loader.configDirectory }

    func reload(then completion: @escaping (XenithConfigOutcome) -> Void) {
        mainThreadOnly()
        waiters.append(completion)
        reload()
    }

    func reload() {
        mainThreadOnly()
        guard !running else { pending = true; return }
        running = true
        queue.async { [loader] in
            let outcome = loader.load()
            DispatchQueue.main.async { self.finish(outcome) }
        }
    }

    private func finish(_ outcome: XenithConfigOutcome) {
        running = false
        let previous = lastOutcome
        lastOutcome = outcome
        switch outcome {
        case .absent:
            if config?.xenithSettings != nil { config?.applyXenith(nil) }
            notice.show(.warning, Self.absentMessage(loader.configDirectory))
        case .xenithMissing:
            notice.show(.error, "OsXLand's config needs Xenith. Install it: brew install jhayonline/xenith/xenith")
        case .failed(let message):
            Self.log.notice("config not applied: \(message, privacy: .public)")
            notice.show(.error, message)
        case .loaded(let settings, let problems):
            Self.log.notice("config applied: \(settings.keybinds.count) binds, \(problems.count) problems")
            config?.applyXenith(settings)
            var problems = problems
            if let wanted = settings.launchAtLogin, let login = LaunchAtLogin.apply(wanted) { problems.append(login) }
            if let beta = settings.betaUpdates, UpdateChannel.shared.getsBetaUpdates != beta {
                UpdateChannel.shared.getsBetaUpdates = beta
            }
            if let slide = Self.slideProblem(settings, macOS14: ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
                                            screenRecording: CGPreflightScreenCaptureAccess()) {
                problems.append(slide)
            }
            if let first = problems.first {
                let more = problems.count > 1 ? " (+\(problems.count - 1) more)" : ""
                notice.show(.warning, first + more)
            } else if previous != nil {
                notice.show(.info, "Config reloaded")
            }
        }
        if pending {
            pending = false
            reload()
            return
        }
        let finished = waiters
        waiters = []
        finished.forEach { $0(outcome) }
    }

    private func watch() {
        guard stream == nil else { return }
        let directory = loader.configDirectory
        let parent = directory.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<XenithConfigCoordinator>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if list.prefix(count).contains(where: me.matters) { me.reload() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [parent.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                               flags) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    static func slideProblem(_ settings: XenithSettings, macOS14: Bool, screenRecording: Bool) -> String? {
        guard settings.workspaceSlideSeconds != nil else { return nil }
        if !macOS14 { return "workspace_switch: Slide needs macOS 14; switching without it" }
        if !screenRecording {
            return "workspace_switch: Slide needs Screen Recording: System Settings → Privacy & Security → Screen Recording"
        }
        return nil
    }

    static func absentMessage(_ directory: URL) -> String {
        let path = (directory.path as NSString).abbreviatingWithTildeInPath
        return "No config, so no keybinds. Write \(path)/src/main.xen (see docs/config.md)"
    }

    func matters(_ path: String) -> Bool {
        Self.matters(path, in: loader.configDirectory.resolvingSymlinksInPath().path)
            || Self.matters(path, in: loader.configDirectory.path)
    }

    static func matters(_ path: String, in directory: String) -> Bool {
        guard path == directory || path.hasPrefix(directory + "/") else { return false }
        let inside = path.dropFirst(directory.count)
        if inside.hasPrefix("/target") || inside.hasPrefix("/.") { return false }
        return inside.isEmpty || inside.hasSuffix(".xen") || inside.hasSuffix(".toml") || inside == "/src"
    }
}

final class ConfigNoticeController {
    enum Kind { case info, warning, error }

    static var presenter: ((Kind, String) -> Bool)?
    static var soundsEnabled = true

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    static func lifetime(_ kind: Kind) -> TimeInterval { kind == .info ? 1.6 : 8 }

    static func soundName(_ kind: Kind) -> String? {
        switch kind {
        case .info: return nil
        case .warning: return "Funk"
        case .error: return "Basso"
        }
    }

    func show(_ kind: Kind, _ text: String) {
        mainThreadOnly()
        close()
        if Self.soundsEnabled, let name = Self.soundName(kind) { NSSound(named: NSSound.Name(name))?.play() }
        if Self.presenter?(kind, text) == true { return }
        let hosting = NSHostingView(rootView: ConfigNoticeView(kind: kind, text: text))
        let size = hosting.fittingSize
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: size.width, height: size.height)
        let top = screen.map { $0.frame.maxY - $0.safeAreaInsets.top } ?? frame.maxY
        let rect = NSRect(x: frame.midX - size.width / 2, y: top - size.height - 6,
                          width: size.width, height: size.height)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isFloatingPanel = true
        p.level = Constants.interfaceWindowLevel
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hosting.frame = NSRect(origin: .zero, size: rect.size)
        p.contentView = hosting
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime(kind), execute: work)
    }

    func close() {
        hideWork?.cancel()
        hideWork = nil
        panel?.close()
        panel = nil
    }

    private func fadeOut() {
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) { [weak self] in
            guard self?.panel === p else { return }
            self?.close()
        }
    }
}

private struct ConfigNoticeView: View {
    let kind: ConfigNoticeController.Kind
    let text: String

    private var symbol: String {
        switch kind {
        case .info: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .info: return .green
        case .warning: return .yellow
        case .error: return .red
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(tint.opacity(kind == .info ? 0.25 : 0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
        )
        .padding(12)
    }
}
