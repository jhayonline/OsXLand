import SwiftUI

struct MenuBarView: View {
    let appDelegate: AppDelegate
    @ObservedObject var config = UserConfig.shared
    @ObservedObject private var menuBarState = MenuBarState.shared
    @ObservedObject private var updateState = UpdateState.shared
    @Environment(\.openWindow) private var openWindow
    #if !OSXLAND_DEBUG_VARIANT
    @ObservedObject var updates: UpdateController
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: HyprSpacing.md) {
            header
            workspacePanel
            actions
        }
        .padding(HyprSpacing.md)
        .frame(width: 320)
        .background(Color.hyprBackground)
        .background(HostingWindowReader { OwnPanelTracker.shared.track($0) })
    }

    private var header: some View {
        HStack(spacing: HyprSpacing.sm) {
            VStack(alignment: .leading, spacing: 4) {
                HyprLockup(markSize: 18)
                Text(config.enabled ? "Tiling active" : "Tiling paused")
                    .font(.hyprMonoXs)
                    .foregroundStyle(config.enabled ? Color.overlayPrimary : Color.hyprTextTertiary)
            }
            Spacer(minLength: HyprSpacing.sm)
            Toggle("", isOn: $config.enabled)
                .toggleStyle(HyprToggleStyle())
                .labelsHidden()
        }
        .padding(.horizontal, HyprSpacing.xs)
    }

    @ViewBuilder
    private var workspacePanel: some View {
        if MenuBarPresentation.showsWorkspaceState(
            enabled: config.enabled,
            indicatorEnabled: true,
            hasData: menuBarState.hasData,
            monitors: menuBarState.monitors,
            scratchpadHasWindows: menuBarState.scratchpadHasWindows) {
            HyprPanel("Workspaces") {
                ForEach(menuBarState.monitors) { monitor in
                    monitorRow(monitor)
                }
                if menuBarState.scratchpadHasWindows {
                    Rectangle()
                        .fill(Color.hyprSeparator)
                        .frame(height: 0.5)
                    HStack(spacing: 4) {
                        Image(nsImage: MenuBarPresentation.scratchpadMarkImage(
                            visible: menuBarState.scratchpadVisible))
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(height: 12)
                            .accessibilityHidden(true)
                        Text("Scratchpad")
                            .font(.hyprMonoXs)
                            .accessibilityLabel(menuBarState.scratchpadVisible ? "Scratchpad, shown" : "Scratchpad")
                        Spacer()
                    }
                    .foregroundStyle(Color.overlaySecondary)
                    .padding(.horizontal, HyprSpacing.md)
                    .padding(.vertical, HyprSpacing.sm)
                }
            }
        }
    }

    private func monitorRow(_ monitor: MenuBarMonitorSnapshot) -> some View {
        VStack(alignment: .leading, spacing: HyprSpacing.sm) {
            HStack(spacing: HyprSpacing.sm) {
                Image(systemName: monitor.isPortrait ? "rectangle.portrait" : "display")
                    .font(.system(size: 11))
                Text(monitor.name).font(.hyprBody).lineLimit(1).truncationMode(.middle)
                Spacer()
            }.foregroundStyle(Color.hyprTextSecondary)
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(25), spacing: 6), count: 5),
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(monitor.workspaces) { workspace in
                    Button {
                        guard config.enabled else { return }
                        appDelegate.windowManager?.handleAction(.switchWorkspace(workspace.id))
                    } label: {
                        Text(UserConfig.workspaceDisplayName(workspace.id, names: config.workspaceNames,
                                                             fallback: "\(workspace.id)"))
                            .font(.hyprMonoSm).lineLimit(1).minimumScaleFactor(0.5)
                            .frame(width: 25, height: 23)
                            .background(RoundedRectangle(cornerRadius: 4).fill(workspace.isActive ? Color.overlayPrimary : (workspace.isOccupied ? Color.overlaySecondary.opacity(0.24) : Color.white.opacity(0.06))))
                            .foregroundStyle(workspace.isActive ? Color.hyprBackground : Color.hyprTextPrimary)
                    }.buttonStyle(.plain).disabled(!config.enabled).help("Switch to \(UserConfig.workspaceDisplayName(workspace.id, names: config.workspaceNames, fallback: "workspace \(workspace.id)"))")
                }
            }
        }
        .padding(.horizontal, HyprSpacing.md)
        .padding(.vertical, HyprSpacing.sm)
    }

    private var actions: some View {
        VStack(spacing: 1) {
            MenuBarRow("Keybinds", icon: "keyboard") {
                appDelegate.windowManager?.handleAction(.showKeybinds)
            } trailing: {
                if let binding = config.keybinds.first(where: { $0.action == .showKeybinds }) {
                    KeybadgeView(bind: binding, fontSize: 11)
                }
            }
            MenuBarRow("Workspace overview", icon: "rectangle.grid.3x2") {
                appDelegate.windowManager?.handleAction(.showWorkspaceOverview)
            } trailing: {
                if let binding = config.keybinds.first(where: { $0.action == .showWorkspaceOverview }) {
                    KeybadgeView(bind: binding, fontSize: 11)
                }
            }
            MenuBarRow("Settings…", icon: "gearshape") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            MenuBarRow("Tutorial", icon: "sparkles") {
                appDelegate.showTutorial()
            }
            MenuBarRow("Retile all spaces", icon: "rectangle.3.group") {
                NotificationCenter.default.post(name: .osXLandRetileAll, object: nil)
            } trailing: {
                if let binding = config.keybinds.first(where: { $0.action == .retileAll }) {
                    KeybadgeView(bind: binding, fontSize: 11)
                }
            }
            #if !OSXLAND_DEBUG_VARIANT
            if RuntimeVariant.updatesManagedExternally {
                MenuBarRow(MenuBarPresentation.managedUpdatesTitle(nixInstall: RuntimeVariant.updatesManagedByNix),
                           icon: "shippingbox", action: {}) {
                    versionLabel
                }
                .disabled(true)
            } else {
                let row = MenuBarPresentation.updateRow(for: updateState.notice, currentVersion: appVersion)
                MenuBarRow(row.title, icon: row.icon, accent: row.highlighted) {
                    updates.activate()
                } trailing: {
                    HStack(spacing: 5) {
                        if !row.highlighted && UpdateChannel.isBeta(appVersion) { BetaBadge() }
                        Text(row.version)
                            .font(.hyprMonoXs)
                            .foregroundStyle(row.highlighted ? Color.hyprCyan : Color.hyprTextTertiary)
                    }
                    .fixedSize()
                }
                .disabled(!UpdatePresentation.canActivate(notice: updateState.notice,
                                                          canCheckForUpdates: updates.canCheckForUpdates))
            }
            #endif
            Rectangle()
                .fill(Color.hyprSeparator)
                .frame(height: 0.5)
                .padding(.vertical, HyprSpacing.xs)
            if XenithConfigCoordinator.shared.hasConfig {
                MenuBarRow("Open Xenith Config", icon: "doc.text") {
                    XenithConfigCoordinator.shared.revealConfig()
                }
            } else {
                MenuBarRow("Create Xenith Config", icon: "doc.badge.plus") {
                    XenithConfigCoordinator.shared.createStarter()
                }
            }
            MenuBarRow("Restart OsXLand", icon: "arrow.clockwise") {
                appDelegate.reopen()
            }
            MenuBarRow("Quit OsXLand", icon: "power", destructive: true) {
                NSApp.terminate(nil)
            }
        }
    }

    private var versionLabel: some View {
        HStack(spacing: 5) {
            if UpdateChannel.isBeta(appVersion) { BetaBadge() }
            Text("v\(appVersion)")
                .font(.hyprMonoXs)
                .foregroundStyle(Color.hyprTextTertiary)
        }
        .fixedSize()
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}

private struct MenuBarRow<Trailing: View>: View {
    let label: String
    let icon: String
    let destructive: Bool
    let accent: Bool
    let action: () -> Void
    let trailing: () -> Trailing

    @State private var hovering = false

    init(_ label: String,
         icon: String,
         destructive: Bool = false,
         accent: Bool = false,
         action: @escaping () -> Void,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.label = label
        self.icon = icon
        self.destructive = destructive
        self.accent = accent
        self.action = action
        self.trailing = trailing
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: HyprSpacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(destructive ? Color.red.opacity(0.85)
                                     : (accent ? Color.hyprCyan : Color.hyprTextSecondary))
                    .frame(width: 16)
                Text(label)
                    .font(accent ? .hyprBody.weight(.semibold) : .hyprBody)
                    .foregroundStyle(destructive ? Color.red.opacity(0.95) : Color.hyprTextPrimary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer()
                trailing()
            }
            .padding(.horizontal, HyprSpacing.md)
            .padding(.vertical, HyprSpacing.sm - 1)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                    .fill(hovering ? Color.hyprTextTertiary.opacity(0.10) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(HyprMotion.snap, value: hovering)
    }
}

enum SettingsWindow {
    static var openWindow: OpenWindowAction?

    @discardableResult
    static func show() -> Bool {
        guard let openWindow else { return false }
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    @discardableResult
    static func show(_ section: SettingsSection, at anchor: SettingsAnchor? = nil,
                     route: SettingsRoute = .shared) -> Bool {
        guard openWindow != nil else { return false }
        route.request = SettingsRoute.Request(section: section, anchor: anchor)
        return show()
    }
}

class MenuBarState: ObservableObject {
    static let shared = MenuBarState()
    @Published var numbersText = ""
    @Published var numberEntries: [MenuBarNumberEntry] = []
    @Published var isFullscreen = false
    @Published var monitors: [MenuBarMonitorSnapshot] = []
    @Published var compactWorkspace: MenuBarCompactWorkspace?
    @Published var hasData = false
    @Published var scratchpadHasWindows = false
    @Published var scratchpadVisible = false
}

struct MenuBarMonitorSnapshot: Equatable, Identifiable {
    let id: Int
    let name: String
    let currentWorkspace: Int
    let isPortrait: Bool
    let workspaces: [MenuBarWorkspaceBadge]

    init(id: Int, name: String, currentWorkspace: Int, isPortrait: Bool,
         workspaces: [MenuBarWorkspaceBadge] = []) {
        self.id = id
        self.name = name
        self.currentWorkspace = currentWorkspace
        self.isPortrait = isPortrait
        self.workspaces = workspaces
    }
}

struct MenuBarNumberEntry: Equatable, Identifiable {
    let id: Int
    let isActive: Bool
}

struct MenuBarWorkspaceBadge: Equatable, Identifiable {
    let id: Int
    let isActive: Bool
    let isOccupied: Bool
}

struct MenuBarCompactWorkspace: Equatable {
    let id: Int
    let isMaximized: Bool
}

enum MenuBarCompactLabel: Equatable {
    case name(String, fullscreen: Bool)
    case symbol(String)
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case full
    case compact
    case hidden

    var id: Self { self }

    var displayName: String {
        switch self {
        case .full: return "Full"
        case .compact: return "Compact"
        case .hidden: return "Hidden"
        }
    }

    static var stored: MenuBarStyle {
        UserDefaults.standard.string(forKey: UserConfig.menuBarStyleKey).flatMap(MenuBarStyle.init) ?? .full
    }

    static func migrated(showIcon: Bool, showIndicator: Bool) -> MenuBarStyle {
        if !showIcon { return .hidden }
        return showIndicator ? .full : .compact
    }
}

enum MenuBarPresentation {
    static func workspaceBadgeRows(_ badges: [MenuBarWorkspaceBadge]) -> [[MenuBarWorkspaceBadge]] {
        stride(from: 0, to: badges.count, by: 5).map { start in
            Array(badges[start..<min(start + 5, badges.count)])
        }
    }

    static func workspaceNumbers(active: Set<Int>, occupied: Set<Int>) -> String {
        let inUse = active.union(occupied).filter { Constants.workspaceRange.contains($0) }.sorted()
        guard !inUse.isEmpty else { return "" }
        let shown = inUse.filter { active.contains($0) }.map(String.init)
        let noun = inUse.count == 1 ? "Workspace" : "Workspaces"
        let list = "\(noun) \(inUse.map(String.init).joined(separator: ", "))"
        guard !shown.isEmpty else { return list }
        return "\(list), showing \(shown.joined(separator: " and "))"
    }

    static func numbersAccessibilityLabel(numbersText: String, scratchpadHasWindows: Bool,
                                          scratchpadVisible: Bool = false) -> String {
        guard scratchpadHasWindows else { return numbersText }
        let stash = "Windows in the scratchpad" + (scratchpadVisible ? ", shown" : "")
        return numbersText.isEmpty ? stash : "\(numbersText). \(stash)"
    }

    static func workspaceNumberEntries(active: Set<Int>, occupied: Set<Int>) -> [MenuBarNumberEntry] {
        active.union(occupied).filter { Constants.workspaceRange.contains($0) }.sorted().map {
            MenuBarNumberEntry(id: $0, isActive: active.contains($0))
        }
    }

    static let numbersFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    static let numbersBadgeHeight: CGFloat = 15
    static let numbersGap: CGFloat = 4
    static let numbersBadgeRadius: CGFloat = 3.5
    static let numbersBadgePadding: CGFloat = 8
    static let numbersPlainPadding: CGFloat = 2

    static let scratchpadMarkLineWidth: CGFloat = 1.3
    static let numbersStripGap: CGFloat = 8
    static let fullscreenSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    static func numbersImage(_ entries: [MenuBarNumberEntry],
                             scratchpadHasWindows: Bool = false,
                             scratchpadVisible: Bool = false,
                             fullscreen: Bool = false) -> NSImage? {
        let arrow = fullscreen
            ? NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right",
                      accessibilityDescription: nil)?.withSymbolConfiguration(fullscreenSymbolConfig)
            : nil
        let entries = arrow == nil ? entries : []
        let hasMark = scratchpadHasWindows
        guard !entries.isEmpty || arrow != nil || hasMark else { return nil }
        let strings = entries.map { numbersText("\($0.id)") }
        let widths = zip(entries, strings).map { entry, text in
            ceil(text.size().width) + (entry.isActive ? numbersBadgePadding : numbersPlainPadding)
        }
        let mark = numbersText("S")
        let markWidth = hasMark ? badgeWidth(mark) : 0
        let stripWidth = arrow.map { ceil($0.size.width) }
            ?? widths.reduce(0, +) + numbersGap * CGFloat(max(entries.count - 1, 0))
        let gap = markWidth > 0 && stripWidth > 0 ? numbersStripGap : 0
        let height = max(numbersBadgeHeight, ceil(arrow?.size.height ?? 0))
        let width = markWidth + gap + stripWidth
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            var x: CGFloat = 0
            if hasMark {
                let slot = NSRect(x: 0, y: (height - numbersBadgeHeight) / 2,
                                  width: markWidth, height: numbersBadgeHeight)
                drawBadge(mark, in: slot, style: scratchpadVisible ? .filled : .outlined, context: context)
                x = markWidth + gap
            }
            if let arrow {
                arrow.draw(in: NSRect(x: x, y: (height - arrow.size.height) / 2,
                                      width: arrow.size.width, height: arrow.size.height))
            }
            for (index, entry) in entries.enumerated() {
                let slot = NSRect(x: x, y: (height - numbersBadgeHeight) / 2,
                                  width: widths[index], height: numbersBadgeHeight)
                drawBadge(strings[index], in: slot, style: entry.isActive ? .filled : .plain, context: context)
                x += widths[index] + numbersGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func scratchpadMarkImage(visible: Bool) -> NSImage {
        let mark = numbersText("S")
        let size = NSSize(width: badgeWidth(mark), height: numbersBadgeHeight)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawBadge(mark, in: rect, style: visible ? .filled : .outlined, context: context)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func numbersText(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: numbersFont, .foregroundColor: NSColor.black])
    }

    static func badgeWidth(_ text: NSAttributedString) -> CGFloat {
        ceil(text.size().width) + numbersBadgePadding
    }

    private enum BadgeStyle { case plain, outlined, filled }

    private static func drawBadge(_ text: NSAttributedString, in slot: NSRect,
                                  style: BadgeStyle, context: CGContext) {
        let size = text.size()
        let origin = NSPoint(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2)
        NSColor.black.set()
        switch style {
        case .plain:
            text.draw(at: origin)
        case .filled:
            NSBezierPath(roundedRect: slot, xRadius: numbersBadgeRadius, yRadius: numbersBadgeRadius).fill()
            context.saveGState()
            context.setBlendMode(.destinationOut)
            text.draw(at: origin)
            context.restoreGState()
        case .outlined:
            let inset = scratchpadMarkLineWidth / 2
            let radius = numbersBadgeRadius - inset
            let ring = NSBezierPath(roundedRect: slot.insetBy(dx: inset, dy: inset),
                                    xRadius: radius, yRadius: radius)
            ring.lineWidth = scratchpadMarkLineWidth
            ring.stroke()
            text.draw(at: origin)
        }
    }

    static func monitorSummary(_ monitors: [MenuBarMonitorSnapshot], names: [String: String]) -> String {
        monitors.map { "\($0.name): \(UserConfig.workspaceDisplayName($0.currentWorkspace, names: names))" }
            .joined(separator: "\n")
    }

    static func showsWorkspaceState(enabled: Bool, indicatorEnabled: Bool,
                                    hasData: Bool, monitors: [MenuBarMonitorSnapshot],
                                    scratchpadHasWindows: Bool) -> Bool {
        enabled && indicatorEnabled && hasData
            && (!monitors.isEmpty || scratchpadHasWindows)
    }

    struct UpdateRow: Equatable {
        let title: String
        let icon: String
        let version: String
        let highlighted: Bool
    }

    static func updateRow(for notice: UpdateNotice?, currentVersion: String) -> UpdateRow {
        switch notice {
        case nil:
            return UpdateRow(title: "Check for updates…", icon: "arrow.down.circle",
                             version: "v\(currentVersion)", highlighted: false)
        case .available(let version):
            return UpdateRow(title: "Update available", icon: "arrow.down.circle.fill",
                             version: "v\(version)", highlighted: true)
        case .ready(let version):
            return UpdateRow(title: "Restart to update", icon: "arrow.clockwise.circle.fill",
                             version: "v\(version)", highlighted: true)
        }
    }

    static func managedUpdatesTitle(nixInstall: Bool) -> String {
        nixInstall ? "Updates are managed by Nix" : "Updates are managed by your package manager"
    }

    static func managedUpdatesHint(nixInstall: Bool) -> String {
        nixInstall
            ? "Update OsXLand through Nix."
            : "To turn the in-app updater back on, run this in Terminal, then quit and reopen OsXLand."
    }

    static func updaterBackOnCommand(nixInstall: Bool) -> String? {
        nixInstall ? nil : "defaults delete com.jhayonline.OsXLand \(RuntimeVariant.updatesManagedExternallyKey)"
    }

    static func updateHelp(for notice: UpdateNotice) -> String {
        switch notice {
        case .available(let version): return "OsXLand \(version) is available"
        case .ready(let version): return "OsXLand \(version) is ready to install"
        }
    }

    static func badgeGlyph(_ name: String) -> String? {
        guard name.count == 1, let char = name.first, char.isASCII,
              char.isLetter || char.isNumber else { return nil }
        return name.lowercased()
    }

    static func compactLabel(_ workspace: MenuBarCompactWorkspace, names: [String: String]) -> MenuBarCompactLabel {
        let name = UserConfig.workspaceDisplayName(workspace.id, names: names, fallback: "")
        guard let glyph = name.isEmpty ? String(workspace.id) : badgeGlyph(name) else {
            return .name(name, fullscreen: workspace.isMaximized)
        }
        return .symbol("\(glyph).square\(workspace.isMaximized ? ".fill" : "")")
    }

    static let compactPointSize: CGFloat = 17
    static let compactCanvasSize = NSSize(width: 20, height: 20)

    static func compactImage(symbol: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: compactPointSize, weight: .medium)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        let canvas = NSImage(size: compactCanvasSize, flipped: false) { rect in
            let origin = NSPoint(x: rect.midX - glyph.size.width / 2,
                                 y: rect.midY - glyph.size.height / 2)
            glyph.draw(in: NSRect(origin: origin, size: glyph.size))
            return true
        }
        canvas.isTemplate = true
        return canvas
    }
}

struct MenuBarLabelText: View {
    let fullscreen: Bool
    let text: String

    var body: some View {
        if fullscreen {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 12, weight: .regular))
        }
    }
}

struct WorkspaceIndicatorLabel: View {
    @ObservedObject private var config = UserConfig.shared
    @ObservedObject private var state = MenuBarState.shared
    @AppStorage(UserConfig.menuBarStyleKey) private var style: MenuBarStyle = .full
    @Environment(\.openWindow) private var openWindow

    @ObservedObject private var updateState = UpdateState.shared

    var body: some View {
        HStack(spacing: 4) {
            content
            if let notice = updateState.notice {
                MenuBarUpdateDot()
                    .help(MenuBarPresentation.updateHelp(for: notice))
            }
        }
        .onAppear { SettingsWindow.openWindow = openWindow }
    }

    @ViewBuilder private var content: some View {
        if style == .compact, state.hasData, let workspace = state.compactWorkspace {
            Group {
                switch MenuBarPresentation.compactLabel(workspace, names: config.workspaceNames) {
                case .name(let name, let fullscreen):
                    HStack(spacing: 5) {
                        MenuBarLabelText(fullscreen: fullscreen, text: name)
                    }
                case .symbol(let symbol):
                    if let image = MenuBarPresentation.compactImage(symbol: symbol) {
                        Image(nsImage: image)
                    } else {
                        Image(systemName: symbol)
                    }
                }
            }
            .help(MenuBarPresentation.monitorSummary(state.monitors, names: config.workspaceNames))
        } else if style != .compact, state.hasData,
                  let image = MenuBarPresentation.numbersImage(
                    state.numberEntries,
                    scratchpadHasWindows: state.scratchpadHasWindows,
                    scratchpadVisible: state.scratchpadVisible,
                    fullscreen: state.isFullscreen) {
            Image(nsImage: image)
                .accessibilityLabel(MenuBarPresentation.numbersAccessibilityLabel(
                    numbersText: state.isFullscreen ? "Full screen" : state.numbersText,
                    scratchpadHasWindows: state.scratchpadHasWindows,
                    scratchpadVisible: state.scratchpadVisible))
                .help(MenuBarPresentation.monitorSummary(state.monitors, names: config.workspaceNames))
        } else {
            Image(systemName: "rectangle.split.2x2")
        }
    }
}

struct MenuBarUpdateDot: View {
    static let glyph = "•"

    var body: some View {
        Text(Self.glyph)
            .accessibilityLabel("Update available")
    }
}
