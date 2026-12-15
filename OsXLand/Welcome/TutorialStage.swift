import SwiftUI

protocol StageStep: Hashable, CaseIterable where AllCases == [Self] {
    var railLabel: String { get }
}

enum OnboardingStep: Int, StageStep {
    case access, superKey, makeItYours

    var railLabel: String {
        switch self {
        case .access: return "Access"
        case .superKey: return "SUPER key"
        case .makeItYours: return "Make it yours"
        }
    }

    var counterLabel: String { "Setup · \(rawValue + 1) of \(Self.allCases.count)" }
}

enum TutorialLesson: Int, StageStep {
    case superKey, moveAround, workspaces, floating, fixWindow, menuBarAndKeys, pause, finish

    var railLabel: String {
        switch self {
        case .superKey: return "SUPER key"
        case .moveAround: return "Move around"
        case .workspaces: return "Workspaces"
        case .floating: return "Floating"
        case .fixWindow: return "Fix a window"
        case .menuBarAndKeys: return "Menu bar & keys"
        case .pause: return "Pause"
        case .finish: return "Finish"
        }
    }

    var next: TutorialLesson? { TutorialLesson(rawValue: rawValue + 1) }

    var counterLabel: String {
        self == .finish ? "Tutorial" : "Lesson \(rawValue + 1) of \(TutorialLesson.finish.rawValue)"
    }

    var nextTitle: String { next.map { "Next: \($0.railLabel)" } ?? "Finish Tutorial" }
}

struct StageAction {
    let title: String
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void
}

enum TutorialStageColor {
    static let navyTop = Color(red: 0x0A/255, green: 0x10/255, blue: 0x24/255)
    static let navyBottom = Color(red: 0x13/255, green: 0x1B/255, blue: 0x3A/255)
    static let glassTop = Color(red: 0x1D/255, green: 0x28/255, blue: 0x55/255)
    static let glassBottom = Color(red: 0x16/255, green: 0x1F/255, blue: 0x45/255)
    static let cyan = Color(red: 0x56/255, green: 0xD8/255, blue: 0xF0/255)
    static let magenta = Color(red: 0xE8/255, green: 0x4B/255, blue: 0xCB/255)
    static let text = Color.white
    static let quiet = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.38)
    static let line = Color.white.opacity(0.10)
    static let surface = Color.white.opacity(0.06)
}

struct StageBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [TutorialStageColor.navyTop, TutorialStageColor.navyBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [TutorialStageColor.cyan.opacity(0.16), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 700)
            RadialGradient(colors: [TutorialStageColor.magenta.opacity(0.14), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 760)
        }
        .ignoresSafeArea()
    }
}

struct TutorialStage<Step: StageStep, Content: View>: View {
    let step: Step
    let completed: Set<Step>
    let counter: String
    var progress: String? = nil
    var note: String? = nil
    let canContinue: Bool
    var exit: StageAction? = nil
    var skip: StageAction? = nil
    var secondary: StageAction? = nil
    let next: StageAction
    var showsRail = true
    var bottomCard: AnyView? = nil
    @ViewBuilder let content: Content
    @Environment(\.stageInsets) private var insets

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let bottomCard {
                bottomCard.padding(.bottom, 8)
            } else {
                bottomBar
            }
        }
        .padding(.leading, insets.leading)
        .padding(.trailing, insets.trailing)
        .padding(.bottom, insets.bottom)
        .background(StageBackdrop())
        .environment(\.colorScheme, .dark)
    }

    private var topBar: some View {
        HStack(spacing: 24) {
            HyprLockup(markSize: 20)
            Spacer(minLength: 0)
            if showsRail { rail }
            Spacer(minLength: 0)
            Text(counter)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(TutorialStageColor.faint)
        }
        .padding(.horizontal, 28)
        .padding(.top, max(22, insets.top + 10))
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(TutorialStageColor.line).frame(height: 1)
        }
    }

    private var rail: some View {
        HStack(spacing: 18) {
            ForEach(Step.allCases, id: \.self) { item in
                let current = item == step
                let done = completed.contains(item)
                VStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: done ? "checkmark.circle.fill"
                              : current ? "circle.inset.filled" : "circle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(done || current ? TutorialStageColor.cyan : TutorialStageColor.faint)
                        Text(item.railLabel)
                            .font(.system(size: 11.5, weight: current ? .semibold : .regular))
                            .foregroundStyle(current ? TutorialStageColor.text
                                             : done ? TutorialStageColor.quiet : TutorialStageColor.faint)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(current ? TutorialStageColor.cyan : .clear)
                        .frame(height: 3)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.railLabel), \(done ? "done" : current ? "current step" : "not started")")
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            if let exit {
                Button(action: exit.action) {
                    HStack(spacing: 6) {
                        Text(exit.title)
                        if exit.shortcut == .cancelAction { StageKeyHint("esc") }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(TutorialStageColor.quiet)
                .keyboardShortcut(exit.shortcut)
            }

            Spacer()

            if let note {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TutorialStageColor.faint)
            }
            if let progress {
                Text(progress)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(canContinue ? TutorialStageColor.cyan : TutorialStageColor.faint)
            }
            if !canContinue, let skip {
                Button(skip.title, action: skip.action)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(TutorialStageColor.quiet)
            }
            if let secondary {
                Button(secondary.title, action: secondary.action)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TutorialStageColor.quiet)
                    .padding(.horizontal, 6)
            }
            StagePrimaryButton(next.title, enabled: canContinue, action: next.action)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .overlay(alignment: .top) {
            Rectangle().fill(TutorialStageColor.line).frame(height: 1)
        }
    }
}

struct TutorialTask {
    let title: String
    let detail: String
    let done: Bool
    var trailing: AnyView? = nil
}

struct TutorialTaskCard<Accessory: View>: View {
    var heading = "Do these to continue"
    let tasks: [TutorialTask]
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tasks.allSatisfy(\.done) ? "All done" : heading)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TutorialStageColor.text)
                Spacer()
                accessory
            }
            .padding(.horizontal, 4)

            VStack(spacing: 2) {
                ForEach(Array(tasks.enumerated()), id: \.offset) { index, task in
                    row(task, current: index == currentIndex)
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 12, trailing: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .tutorialGlass(cornerRadius: 14)
    }

    private var currentIndex: Int? { tasks.firstIndex { !$0.done } }

    private func row(_ task: TutorialTask, current: Bool) -> some View {
        HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(current ? TutorialStageColor.cyan : Color.clear)
                .frame(width: 3, height: 16)
                .padding(.top, 2)
            Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(task.done || current ? TutorialStageColor.cyan : TutorialStageColor.faint)
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(.system(size: 13, weight: current ? .semibold : .regular))
                    .foregroundStyle(task.done ? TutorialStageColor.quiet : TutorialStageColor.text)
                Text(task.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(TutorialStageColor.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let trailing = task.trailing {
                trailing
            } else if task.done {
                Text("Done")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TutorialStageColor.cyan)
                    .padding(.top, 1)
            }
        }
        .padding(.vertical, 6)
        .padding(.trailing, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(task.done ? "done" : current ? "to do next" : "to do")
    }
}

extension TutorialTaskCard where Accessory == EmptyView {
    init(heading: String = "Do these to continue", tasks: [TutorialTask]) {
        self.init(heading: heading, tasks: tasks) { EmptyView() }
    }
}

extension View {
    func tutorialGlass(cornerRadius: CGFloat, opaque: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let alpha = opaque ? 1 : 0.86
        return self
            .background(
                shape.fill(LinearGradient(colors: [TutorialStageColor.glassTop.opacity(alpha),
                                                   TutorialStageColor.glassBottom.opacity(alpha)],
                                          startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }
}

struct StagePrimaryButton: View {
    let title: String
    let enabled: Bool
    var showsArrow = true
    var isDefault = true
    let action: () -> Void

    init(_ title: String, enabled: Bool = true, showsArrow: Bool = true, isDefault: Bool = true,
         action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.showsArrow = showsArrow
        self.isDefault = isDefault
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if showsArrow {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(enabled ? TutorialStageColor.navyTop : TutorialStageColor.faint)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: HyprRadius.md + 1, style: .continuous)
                    .fill(enabled ? TutorialStageColor.cyan : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HyprRadius.md + 1, style: .continuous)
                    .strokeBorder(enabled ? .clear : TutorialStageColor.faint, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(isDefault ? .defaultAction : nil)
    }
}

struct StageSecondaryButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(TutorialStageColor.cyan)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .overlay(
                    RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                        .strokeBorder(TutorialStageColor.cyan.opacity(0.6), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

struct StageQuietButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(TutorialStageColor.quiet)
            .fixedSize()
    }
}

struct StageKeyHint: View {
    let label: String
    init(_ label: String) { self.label = label }

    var body: some View {
        Text(label)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(TutorialStageColor.quiet)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: HyprRadius.sm, style: .continuous)
                    .strokeBorder(TutorialStageColor.faint, lineWidth: 1)
            )
    }
}

struct StageChord: View {
    let bind: Keybind
    let superKey: SuperKey

    private var otherLabels: [String] {
        let labels = bind.badgeLabels()
        return bind.modifiers.contains(.superKey) ? Array(labels.dropFirst()) : labels
    }

    var body: some View {
        HStack(spacing: 3) {
            if bind.modifiers.contains(.superKey) {
                Text(superKey.displayName)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TutorialStageColor.cyan)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(TutorialStageColor.cyan.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                        .strokeBorder(TutorialStageColor.cyan.opacity(0.5), lineWidth: 1))
            }
            ForEach(Array(otherLabels.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TutorialStageColor.text)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .frame(minWidth: 24)
                    .background(TutorialStageColor.surface,
                                in: RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([bind.modifiers.contains(.superKey) ? superKey.displayName : nil].compactMap { $0 }
                             + otherLabels).joined(separator: " "))
    }
}

struct StageStatusChip: View {
    let icon: String
    let label: String
    let lit: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(label)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(lit ? TutorialStageColor.cyan : TutorialStageColor.quiet)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(TutorialStageColor.surface, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

private struct StageInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

extension EnvironmentValues {
    var stageInsets: EdgeInsets {
        get { self[StageInsetsKey.self] }
        set { self[StageInsetsKey.self] = newValue }
    }
}

final class StageInsets: ObservableObject {
    @Published var value = EdgeInsets()

    static func of(_ screen: NSScreen) -> EdgeInsets {
        let frame = screen.frame, visible = screen.visibleFrame
        return EdgeInsets(top: frame.maxY - visible.maxY, leading: visible.minX - frame.minX,
                          bottom: visible.minY - frame.minY, trailing: frame.maxX - visible.maxX)
    }
}

struct CardHost<Content: View>: View {
    static var shadowRoom: CGFloat { 28 }
    let content: Content
    let onSize: (CGSize) -> Void

    var body: some View {
        content
            .fixedSize()
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onSize(geo.size) }
                    .onChange(of: geo.size) { onSize($0) }
            })
            .padding(Self.shadowRoom)
    }
}

private struct StageRoot<Content: View>: View {
    @ObservedObject var insets: StageInsets
    let content: Content

    var body: some View {
        content.environment(\.stageInsets, insets.value)
    }
}

final class TutorialWindowController {
    private(set) var window: NSWindow?
    private let insets = StageInsets()
    private var screenObserver: NSObjectProtocol?

    private final class StageWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    static func level(forAccess access: Bool) -> NSWindow.Level {
        access ? .normal : Constants.interfaceWindowLevel
    }

    func show<V: View>(_ view: V, level: NSWindow.Level) {
        dismiss()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.frame else { return }
        let win = StageWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        if let screen { insets.value = StageInsets.of(screen) }
        win.contentViewController = NSHostingController(rootView: StageRoot(insets: insets, content: view))
        win.setFrame(frame, display: true)
        win.level = level
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.fullScreenAuxiliary]
        win.title = "OsXLand Tutorial"
        window = win
        bringToFront()
        OwnPanelTracker.shared.track(win)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let screen = self.window?.screen else { return }
            self.insets.value = StageInsets.of(screen)
            if let bar = self.bar { self.place(bar, on: screen) }
        }
    }

    var coversScreen: Bool {
        guard let window, window.isVisible else { return false }
        return !window.ignoresMouseEvents
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() {
        hideBar()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        window?.close()
        window = nil
    }

    private var bar: NSPanel?

    static let backdropLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    func setPracticeMode(_ on: Bool, level: NSWindow.Level) {
        guard let window else { return }
        window.level = on ? Self.backdropLevel : level
        window.ignoresMouseEvents = on
        if on {
            OwnPanelTracker.shared.untrack(window)
            window.orderBack(nil)
        } else {
            OwnPanelTracker.shared.track(window)
            bringToFront()
        }
    }

    func showBar<V: View>(_ view: V, onHeight: @escaping (CGFloat) -> Void = { _ in },
                          confirmation: LeaveConfirmation = LeaveConfirmation(),
                          actions: LessonCardActions = LessonCardActions()) {
        hideBar()
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let panel = NSPanel(contentRect: .zero,
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let card = LeaveConfirmSwitch(confirmation: confirmation, actions: actions, content: view)
        let hosting = NSHostingView(rootView: CardHost(content: card) { [weak self, weak panel] size in
            guard let self, let panel, let screen = self.window?.screen ?? NSScreen.main else { return }
            self.barSize = size
            self.place(panel, on: screen)
            onHeight(size.height)
        })
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = Constants.interfaceWindowLevel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let fit = hosting.fittingSize
        let room = CardHost<EmptyView>.shadowRoom
        barSize = CGSize(width: fit.width - 2 * room, height: fit.height - 2 * room)
        place(panel, on: screen)
        panel.orderFrontRegardless()
        bar = panel
        onHeight(barSize.height)
    }

    private var barSize: CGSize = .zero

    private func place(_ panel: NSPanel, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let room = CardHost<EmptyView>.shadowRoom
        let size = CGSize(width: barSize.width + 2 * room, height: barSize.height + 2 * room)
        panel.setFrame(NSRect(x: visible.midX - size.width / 2,
                              y: visible.minY + 8 - room,
                              width: size.width, height: size.height), display: true)
    }

    func hideBar() {
        bar?.close()
        bar = nil
    }
}
