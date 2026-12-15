import Combine
import SwiftUI

final class MoveAroundLessonModel: ObservableObject {
    @Published var focusedAway = false
    @Published var focusedBack = false
    @Published var swapped = false

    let practice: PracticeSession
    private let window: TimeInterval
    private let now: () -> Date
    private var lastFocusKey: Date?
    private var lastSwapKey: Date?
    private var origin: Int?
    private var lastFocused: Int?
    private var lastOrder: [Int] = []
    private var cancellables: Set<AnyCancellable> = []
    private var observer: NSObjectProtocol?

    init(practice: PracticeSession, window: TimeInterval = 2.5, now: @escaping () -> Date = Date.init) {
        self.practice = practice
        self.window = window
        self.now = now
    }

    var tasksDone: Int { [focusedAway, focusedBack, swapped].filter { $0 }.count }
    var taskCount: Int { 3 }
    var isDone: Bool { tasksDone == taskCount }

    func start() {
        stop()
        lastFocused = practice.focused
        lastOrder = practice.order
        observer = NotificationCenter.default.addObserver(
            forName: .osXLandActionDispatched, object: nil, queue: .main
        ) { [weak self] note in
            switch note.userInfo?["action"] as? String {
            case "focusDirection": self?.noteFocusKey()
            case "swapDirection": self?.noteSwapKey()
            default: break
            }
        }
        practice.$focused.dropFirst().sink { [weak self] in self?.noteFocused($0) }.store(in: &cancellables)
        practice.$order.dropFirst().sink { [weak self] in self?.noteOrder($0) }.store(in: &cancellables)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        cancellables = []
    }

    func noteFocusKey() {
        lastFocusKey = now()
        guard !practice.isRunning else { return }
        if !focusedAway { mark(\.focusedAway) } else if !focusedBack { mark(\.focusedBack) }
    }

    func noteSwapKey() {
        lastSwapKey = now()
        if !practice.isRunning, !swapped { mark(\.swapped) }
    }

    func noteFocused(_ focused: Int?) {
        defer { lastFocused = focused ?? lastFocused }
        guard let focused, let previous = lastFocused, focused != previous, recent(lastFocusKey) else { return }
        if !focusedAway {
            origin = previous
            mark(\.focusedAway)
        } else if !focusedBack, focused == origin {
            mark(\.focusedBack)
        }
    }

    func noteOrder(_ order: [Int]) {
        defer { lastOrder = order }
        guard !swapped, !lastOrder.isEmpty, order != lastOrder,
              Set(order) == Set(lastOrder), recent(lastSwapKey) else { return }
        mark(\.swapped)
    }

    private func recent(_ date: Date?) -> Bool {
        guard let date else { return false }
        return now().timeIntervalSince(date) <= window
    }

    private func mark(_ key: ReferenceWritableKeyPath<MoveAroundLessonModel, Bool>) {
        withAnimation(HyprMotion.snap) { self[keyPath: key] = true }
    }
}

struct BarTask {
    let title: String
    let bind: Keybind?
    let done: Bool
    var button: (title: String, action: () -> Void)? = nil
    var why: String? = nil
}

struct LessonBar: View {
    let lesson: TutorialLesson
    var why: String = ""
    let tasks: [BarTask]
    let superKey: SuperKey
    var blocked: String? = nil
    var accessory: AnyView? = nil
    var nextIsDefault = false
    let onExit: () -> Void
    let onNext: () -> Void

    static let width: CGFloat = 380
    static let maxWidth: CGFloat = 460
    static let cornerRadius: CGFloat = 14
    @Environment(\.lessonCardActions) private var actions

    private var done: Int { tasks.filter(\.done).count }
    private var allDone: Bool { !tasks.isEmpty && done == tasks.count }
    private var current: BarTask? { tasks.first { !$0.done } }

    var whyLine: String? {
        let line = blocked == nil ? (current?.why ?? why) : why
        return line.isEmpty ? nil : line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let blocked {
                Text(blocked)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TutorialStageColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let current {
                step(current)
            } else if allDone {
                allDoneRow
            }
            if whyLine != nil || actions.startOver != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let whyLine {
                        Text(whyLine)
                            .font(.system(size: 11))
                            .foregroundStyle(TutorialStageColor.quiet)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let startOver = actions.startOver {
                        Button("Start over", action: startOver)
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TutorialStageColor.cyan)
                            .fixedSize()
                    }
                }
                .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minWidth: Self.width, maxWidth: Self.maxWidth, alignment: .leading)
        .background(Self.glass)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(menu: false)
            headerRow(menu: true)
        }
    }

    static func rowOneFits(lesson: TutorialLesson, taskCount: Int) -> Bool {
        let bar = LessonBar(lesson: lesson,
                            tasks: Array(repeating: BarTask(title: "", bind: nil, done: false), count: taskCount),
                            superKey: .capsLock, onExit: {}, onNext: {})
        let room = maxWidth - 28
        func width(_ menu: Bool) -> CGFloat {
            NSHostingView(rootView: bar.headerRow(menu: menu).fixedSize()).fittingSize.width
        }
        return width(false) <= room || width(true) <= room
    }

    func headerRow(menu: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text("\(lesson.rawValue + 1) · \(lesson.railLabel)")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(TutorialStageColor.text)
                .fixedSize()
            if blocked == nil, !tasks.isEmpty { dots }
            if let accessory { accessory }
            Spacer(minLength: 4)
            if menu {
                Menu {
                    Button("Skip Tutorial", action: onExit)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TutorialStageColor.quiet)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: Skip Tutorial")
                .accessibilityLabel("More")
            } else {
                Button("Skip Tutorial", action: onExit)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(TutorialStageColor.faint)
                    .fixedSize()
            }
            if blocked != nil || !allDone {
                StageQuietButton("Skip Lesson", action: onNext)
            }
            if blocked == nil {
                Self.nextButton(lesson.next == .finish ? "Finish" : "Next", enabled: allDone,
                                isDefault: nextIsDefault, action: onNext)
            }
        }
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(Array(tasks.enumerated()), id: \.offset) { index, task in
                let isCurrent = index == tasks.firstIndex { !$0.done }
                Circle()
                    .fill(task.done ? TutorialStageColor.cyan
                          : isCurrent ? Color.clear : TutorialStageColor.faint.opacity(0.6))
                    .overlay { if isCurrent { Circle().strokeBorder(Self.accent, lineWidth: 1.5) } }
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(tasks.count) done")
    }

    private func step(_ task: BarTask) -> some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Self.accent)
                .frame(width: 3, height: 16)
            Text(task.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(TutorialStageColor.text)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if let bind = task.bind {
                StageChord(bind: bind, superKey: superKey)
            }
            if let button = task.button {
                StageSecondaryButton(button.title, action: button.action)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(task.title), to do next")
    }

    private var allDoneRow: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(TutorialStageColor.cyan)
            Text("All done")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(TutorialStageColor.text)
        }
    }

    private static func nextButton(_ title: String, enabled: Bool, isDefault: Bool,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(enabled ? TutorialStageColor.navyTop : TutorialStageColor.faint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                .fill(enabled ? TutorialStageColor.cyan : .clear))
            .overlay(RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                .strokeBorder(enabled ? .clear : TutorialStageColor.faint, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(isDefault ? .defaultAction : nil)
        .fixedSize()
    }

    static var glass: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        return BehindWindowBlur(cornerRadius: cornerRadius)
            .overlay(shape.fill(LinearGradient(colors: [TutorialStageColor.glassTop.opacity(0.55),
                                                        TutorialStageColor.glassBottom.opacity(0.48)],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.07)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(alignment: .top) {
                accent.frame(height: 1.5).padding(.horizontal, 16).opacity(0.85)
            }
            .background(OuterShadow(shape: shape, color: .black.opacity(0.35)))
    }

    static let accent = LinearGradient(colors: [TutorialStageColor.magenta, TutorialStageColor.cyan],
                                       startPoint: .leading, endPoint: .trailing)
}

struct MoveAroundLessonBar: View {
    @ObservedObject var model: MoveAroundLessonModel
    @ObservedObject var config: UserConfig = .shared
    let onExit: () -> Void
    let onNext: () -> Void

    var body: some View {
        LessonBar(
            lesson: .moveAround,
            tasks: [
                BarTask(title: "Focus the next window", bind: bind { $0 == .focusDirection(.right) },
                        done: model.focusedAway,
                        why: "The focused window is the one your keys go to."),
                BarTask(title: "Focus back", bind: bind { $0 == .focusDirection(.left) },
                        done: model.focusedBack,
                        why: "Your hands stay on the keyboard, no trip to the mouse."),
                BarTask(title: "Swap two windows", bind: bind { $0 == .swapDirection(.right) },
                        done: model.swapped,
                        why: "Swap moves the window itself, not just the focus."),
            ],
            superKey: config.superKey,
            onExit: onExit,
            onNext: onNext)
    }

    private func bind(_ match: (Action) -> Bool) -> Keybind? {
        config.keybinds.first { match($0.action) }
    }
}
