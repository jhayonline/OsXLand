import Combine
import SwiftUI

enum StageScreen: Equatable {
    case onboarding(OnboardingStep)
    case tutorial(TutorialLesson)
}

final class StageSession: ObservableObject {
    @Published private(set) var screen: StageScreen
    @Published private(set) var onboardingDone: Set<OnboardingStep> = []
    @Published private(set) var lessonsDone: Set<TutorialLesson> = []
    let access = AccessStepModel()
    let superKeyLesson = SuperKeyLessonModel()
    let superKeyHold = SuperKeyHoldWatcher()
    let practice: PracticeSession
    let moveAround: MoveAroundLessonModel
    let workspaces: WorkspacesLessonModel
    let floating: FloatingLessonModel
    let fixWindow: FixWindowLessonModel
    let menuBarAndKeys: MenuBarAndKeysLessonModel
    let pause: PauseLessonModel
    let accessOnly: Bool
    private var escMonitor: Any?
    private var localEscMonitor: Any?
    let leaveConfirmation = LeaveConfirmation()
    private(set) var resumedAt: TutorialLesson?
    var resumeDefaults: UserDefaults = .standard
    @Published var keepFloatersInFront = true
    @Published private(set) var awaitingScreenRecording: Bool?
    var config: UserConfig = .shared
    var screenRecording: ScreenRecordingAccess = .shared
    private var screenRecordingWatch: AnyCancellable?

    static let builtOnboarding: [OnboardingStep] = [.access, .superKey, .makeItYours]
    static let builtLessons: [TutorialLesson] = TutorialLesson.allCases
    static let practiceLessons: Set<TutorialLesson> = [.moveAround, .workspaces, .floating, .fixWindow,
                                                       .menuBarAndKeys, .pause]

    private let controller = TutorialWindowController()
    var onClose: () -> Void = {}
    var onQuit: () -> Void = {}
    var onTutorialStart: () -> Void = {}
    private(set) var tutorialStarted = false

    private func noteTutorialStart() {
        guard !tutorialStarted else { return }
        tutorialStarted = true
        onTutorialStart()
    }

    static func onboarding(accessGranted: Bool, practiceHost: PracticeHost? = nil) -> StageSession {
        let first = accessGranted ? builtOnboarding.first { $0 != .access } ?? .makeItYours : .access
        let session = StageSession(screen: .onboarding(first), practiceHost: practiceHost)
        if accessGranted { session.onboardingDone.insert(.access) }
        return session
    }

    static func accessOnly() -> StageSession {
        StageSession(screen: .onboarding(.access), accessOnly: true)
    }

    static func tutorial(practiceHost: PracticeHost? = nil, resume: TutorialLesson? = nil) -> StageSession {
        let start = resume.flatMap { builtLessons.contains($0) && $0 != .finish ? $0 : nil } ?? builtLessons[0]
        let session = StageSession(screen: .tutorial(start), practiceHost: practiceHost)
        if start != builtLessons[0] { session.resumedAt = start }
        return session
    }

    init(screen: StageScreen, practiceHost: PracticeHost? = nil, accessOnly: Bool = false) {
        self.screen = screen
        self.accessOnly = accessOnly
        practice = PracticeSession(host: practiceHost)
        moveAround = MoveAroundLessonModel(practice: practice)
        workspaces = WorkspacesLessonModel(practice: practice)
        floating = FloatingLessonModel(practice: practice)
        fixWindow = FixWindowLessonModel(practice: practice)
        menuBarAndKeys = MenuBarAndKeysLessonModel(practice: practice)
        pause = PauseLessonModel(practice: practice)
    }

    private var lessonModels: [PracticeLessonModel] { [workspaces, floating, fixWindow, menuBarAndKeys, pause] }

    private var isPractice: Bool {
        if case let .tutorial(lesson) = screen { return Self.practiceLessons.contains(lesson) }
        return false
    }

    var isShowing: Bool { controller.window != nil }

    func show() {
        controller.show(StageFlowView(session: self), level: level)
        addEscMonitor()
        if case .tutorial = screen { noteTutorialStart() }
        enterScreen(wasPractice: false)
    }

    private var level: NSWindow.Level {
        TutorialWindowController.level(forAccess: screen == .onboarding(.access) || awaitingScreenRecording != nil)
    }

    func grantAccess() {
        access.grant(beside: controller.window) { [weak self] in self?.controller.bringToFront() }
    }

    func noteAccessGranted() { access.refresh() }

    func nextOnboardingStep() {
        guard case let .onboarding(step) = screen else { return }
        onboardingDone.insert(step)
        if accessOnly { return close() }
        let built = Self.builtOnboarding
        if let index = built.firstIndex(of: step), index + 1 < built.count {
            go(to: .onboarding(built[index + 1]))
        }
    }

    var canGoBack: Bool {
        guard case let .onboarding(step) = screen,
              let index = Self.builtOnboarding.firstIndex(of: step), index > 0 else { return false }
        return Self.builtOnboarding[index - 1] != .access
    }

    func previousOnboardingStep() {
        guard case let .onboarding(step) = screen,
              let index = Self.builtOnboarding.firstIndex(of: step), index > 0 else { return }
        let previous = Self.builtOnboarding[index - 1]
        guard previous != .access else { return }
        go(to: .onboarding(previous))
    }

    func finishOnboarding(takeTutorial: Bool) {
        config.keepFloatingWindowsInFront = keepFloatersInFront
        if keepFloatersInFront, !screenRecording.isGrantedHere {
            hyprLog(.notice, .lifecycle, "onboarding: floaters in front on, waiting on screen recording")
            awaitingScreenRecording = takeTutorial
            controller.window?.level = level
            screenRecordingWatch = screenRecording.$state.dropFirst().removeDuplicates()
                .filter { $0 == .granted || $0 == .needsReopen }
                .sink { [weak self] _ in self?.controller.bringToFront() }
            if takeTutorial { resumeDefaults.set(true, forKey: AppDelegate.tutorialAfterReopenKey) }
            return
        }
        completeOnboarding(takeTutorial: takeTutorial)
    }

    func continuePastScreenRecording() {
        guard let takeTutorial = awaitingScreenRecording else { return }
        completeOnboarding(takeTutorial: takeTutorial)
    }

    func backFromScreenRecording() {
        stopAwaitingScreenRecording()
    }

    private func stopAwaitingScreenRecording() {
        awaitingScreenRecording = nil
        screenRecordingWatch = nil
        controller.window?.level = level
        resumeDefaults.removeObject(forKey: AppDelegate.tutorialAfterReopenKey)
    }

    private func completeOnboarding(takeTutorial: Bool) {
        stopAwaitingScreenRecording()
        onboardingDone.insert(.makeItYours)
        if takeTutorial {
            noteTutorialStart()
            go(to: .tutorial(Self.builtLessons[0]))
        } else {
            close()
        }
    }

    func nextLesson() {
        guard case let .tutorial(lesson) = screen else { return }
        lessonsDone.insert(lesson)
        let built = Self.builtLessons
        if let index = built.firstIndex(of: lesson), index + 1 < built.count {
            go(to: .tutorial(built[index + 1]))
        } else {
            finishTutorial()
        }
    }

    func finishTutorial() {
        TutorialResume.clear(resumeDefaults)
        close()
    }

    func leaveEarly() {
        noteLeaving()
        close()
    }

    func noteLeaving() {
        guard case let .tutorial(lesson) = screen, lesson != .finish else { return }
        TutorialResume.save(lesson, resumeDefaults)
    }

    func startOver() {
        TutorialResume.clear(resumeDefaults)
        resumedAt = nil
        leaveConfirmation.isAsking = false
        go(to: .tutorial(Self.builtLessons[0]))
    }

    func escPressed() {
        guard case let .tutorial(lesson) = screen, lesson != .finish else { return }
        leaveConfirmation.isAsking.toggle()
    }

    func keepGoing() { leaveConfirmation.isAsking = false }

    func close() {
        leaveConfirmation.isAsking = false
        stopScreen()
        cleanUp()
        removeEscMonitor()
        controller.dismiss()
        onClose()
    }

    func cleanUp() {
        practice.closeOsXLandPanels()
        practice.end()
        PauseLessonModel.resumeOwnedPause(config: .shared)
    }

    private func go(to next: StageScreen) {
        let wasPractice = isPractice
        stopScreen()
        screen = next
        enterScreen(wasPractice: wasPractice)
    }

    private func enterScreen(wasPractice: Bool) {
        if isPractice, !practice.isActive {
            practice.begin()
            if practice.isActive { controller.setPracticeMode(true, level: level) }
        } else if !isPractice, wasPractice {
            cleanUp()
            controller.setPracticeMode(false, level: level)
        } else if !isPractice {
            controller.window?.level = level
        }
        startScreen()
    }

    func practiceBlocked(_ lesson: TutorialLesson) -> String? {
        guard Self.windowLessons.contains(lesson) else { return nil }
        if let reason = practice.unavailable { return reason }
        if lesson == .workspaces, practice.otherWorkspace == nil { return PracticeSession.needsSecondEmptyWorkspace }
        return nil
    }

    static let windowLessons: Set<TutorialLesson> = [.moveAround, .workspaces, .floating, .fixWindow]

    private func startScreen() {
        if case .tutorial(.workspaces) = screen { practice.pickSendTarget() }
        if case let .tutorial(lesson) = screen, let reason = practiceBlocked(lesson) {
            controller.showBar(LessonBar(lesson: lesson,
                                         why: "This lesson runs on practice windows, never on yours.",
                                         tasks: [], superKey: UserConfig.shared.superKey, blocked: reason,
                                         onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
            return
        }
        switch screen {
        case .tutorial(.superKey): superKeyLesson.start()
        case .onboarding(.superKey): superKeyHold.start()
        case .tutorial(.moveAround):
            moveAround.start()
            controller.showBar(MoveAroundLessonBar(model: moveAround, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        case .tutorial(.workspaces):
            workspaces.start()
            controller.showBar(WorkspacesLessonBar(model: workspaces, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        case .tutorial(.floating):
            floating.start()
            controller.showBar(FloatingLessonBar(model: floating, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        case .tutorial(.fixWindow):
            fixWindow.start()
            controller.showBar(FixWindowLessonBar(model: fixWindow, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        case .tutorial(.menuBarAndKeys):
            menuBarAndKeys.start()
            controller.showBar(MenuBarAndKeysLessonBar(model: menuBarAndKeys, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        case .tutorial(.pause):
            pause.start()
            controller.showBar(PauseLessonBar(model: pause, onExit: exit, onNext: next), onHeight: cardHeight, confirmation: leaveConfirmation, actions: cardActions)
        default: break
        }
    }

    private var exit: () -> Void { { [weak self] in self?.leaveEarly() } }
    var cardActions: LessonCardActions {
        var actions = LessonCardActions(onKeepGoing: { [weak self] in self?.keepGoing() },
                                        onLeave: { [weak self] in self?.leaveEarly() })
        if case let .tutorial(lesson) = screen, lesson == resumedAt {
            actions.startOver = { [weak self] in self?.startOver() }
        }
        return actions
    }

    private var cardHeight: (CGFloat) -> Void { { [weak self] in self?.practice.setCardHeight($0) } }
    private var next: () -> Void { { [weak self] in self?.nextLesson() } }

    private func stopScreen() {
        superKeyLesson.stop()
        superKeyHold.stop()
        moveAround.stop()
        lessonModels.forEach { $0.stop() }
        controller.hideBar()
    }

    static func escAsksToLeave(screen: StageScreen, keyCode: UInt16,
                               onStage: Bool, helperIsFront: Bool) -> Bool {
        guard keyCode == 53, case let .tutorial(lesson) = screen, lesson != .finish else { return false }
        return onStage || helperIsFront
    }

    static func returnKeepsGoing(asking: Bool, keyCode: UInt16, onStage: Bool, helperIsFront: Bool) -> Bool {
        asking && (keyCode == 36 || keyCode == 76) && (onStage || helperIsFront)
    }

    private func addEscMonitor() {
        if escMonitor == nil {
            escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return }
                let helperFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    == PracticeSession.helperBundleID
                let onStage = self.controller.coversScreen
                if Self.escAsksToLeave(screen: self.screen, keyCode: event.keyCode,
                                       onStage: onStage, helperIsFront: helperFront) {
                    DispatchQueue.main.async { self.escPressed() }
                } else if Self.returnKeepsGoing(asking: self.leaveConfirmation.isAsking, keyCode: event.keyCode,
                                                onStage: onStage, helperIsFront: helperFront) {
                    DispatchQueue.main.async { self.keepGoing() }
                }
            }
        }
        if localEscMonitor == nil {
            localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let stage = self.controller.window else { return event }
                let onStage = event.window === stage
                if Self.escAsksToLeave(screen: self.screen, keyCode: event.keyCode,
                                       onStage: onStage, helperIsFront: false) {
                    DispatchQueue.main.async { self.escPressed() }
                    return nil
                }
                if Self.returnKeepsGoing(asking: self.leaveConfirmation.isAsking, keyCode: event.keyCode,
                                         onStage: onStage, helperIsFront: false) {
                    DispatchQueue.main.async { self.keepGoing() }
                    return nil
                }
                return event
            }
        }
    }

    private func removeEscMonitor() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        if let localEscMonitor { NSEvent.removeMonitor(localEscMonitor) }
        escMonitor = nil
        localEscMonitor = nil
    }
}

struct StageFlowView: View {
    @ObservedObject var session: StageSession

    var body: some View {
        switch session.screen {
        case .onboarding(.access):
            AccessStepView(model: session.access,
                           onGrant: { session.grantAccess() },
                           onQuit: { session.onQuit() },
                           onNext: { session.nextOnboardingStep() },
                           nextTitle: session.accessOnly ? "Done" : "Next: \(nextOnboardingLabel)",
                           standalone: session.accessOnly)
        case .onboarding(.superKey):
            SuperKeyPickerView(watcher: session.superKeyHold,
                              completed: session.onboardingDone,
                              onNext: { session.nextOnboardingStep() })
        case .onboarding:
            if let takeTutorial = session.awaitingScreenRecording {
                ScreenRecordingStepView(access: session.screenRecording,
                                        completed: session.onboardingDone,
                                        takeTutorial: takeTutorial,
                                        onBack: { session.backFromScreenRecording() },
                                        onContinue: { session.continuePastScreenRecording() })
            } else {
                MakeItYoursView(completed: session.onboardingDone,
                                keepFloatersInFront: $session.keepFloatersInFront,
                                onBack: session.canGoBack ? { session.previousOnboardingStep() } : nil,
                                onSkipTutorial: { session.finishOnboarding(takeTutorial: false) },
                                onTakeTutorial: { session.finishOnboarding(takeTutorial: true) })
            }
        case .tutorial(let lesson) where StageSession.practiceLessons.contains(lesson):
            StageBackdrop()
        case .tutorial(.finish):
            FinishView(completed: session.lessonsDone, onDone: { session.finishTutorial() })
        case .tutorial:
            SuperKeyLessonView(model: session.superKeyLesson,
                              completed: session.lessonsDone,
                              leave: session.leaveConfirmation,
                              actions: session.cardActions,
                              onExit: { session.leaveEarly() },
                              onNext: { session.nextLesson() })
        }
    }

    private var nextOnboardingLabel: String {
        StageSession.builtOnboarding.dropFirst().first?.railLabel ?? ""
    }
}

final class LeaveConfirmation: ObservableObject {
    @Published var isAsking = false
}

struct LessonCardActions {
    var startOver: (() -> Void)? = nil
    var onKeepGoing: () -> Void = {}
    var onLeave: () -> Void = {}
}

private struct LessonCardActionsKey: EnvironmentKey {
    static let defaultValue = LessonCardActions()
}

extension EnvironmentValues {
    var lessonCardActions: LessonCardActions {
        get { self[LessonCardActionsKey.self] }
        set { self[LessonCardActionsKey.self] = newValue }
    }
}

enum TutorialResume {
    static let key = "tutorialResumeLesson"

    static func load(_ defaults: UserDefaults = .standard) -> TutorialLesson? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return TutorialLesson(rawValue: defaults.integer(forKey: key))
    }

    static func save(_ lesson: TutorialLesson, _ defaults: UserDefaults = .standard) {
        defaults.set(lesson.rawValue, forKey: key)
    }

    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

struct LeaveConfirmSwitch<Content: View>: View {
    @ObservedObject var confirmation: LeaveConfirmation
    let actions: LessonCardActions
    let content: Content

    var body: some View {
        Group {
            if confirmation.isAsking {
                LeaveConfirmCard(onKeepGoing: actions.onKeepGoing, onLeave: actions.onLeave)
            } else {
                content
            }
        }
        .environment(\.lessonCardActions, actions)
    }
}

struct LeaveConfirmCard: View {
    let onKeepGoing: () -> Void
    let onLeave: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Leave the tutorial?")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TutorialStageColor.text)
                Text("You can pick up here later.")
                    .font(.system(size: 11))
                    .foregroundStyle(TutorialStageColor.quiet)
            }
            Spacer(minLength: 8)
            StageQuietButton("Leave", action: onLeave)
            Button(action: onKeepGoing) {
                Text("Keep Going")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TutorialStageColor.navyTop)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: HyprRadius.md, style: .continuous)
                        .fill(TutorialStageColor.cyan))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: LessonBar.width, alignment: .leading)
        .background(LessonBar.glass)
        .environment(\.colorScheme, .dark)
    }
}
