import AppKit

enum RubberBand {
    static func stretch(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
        guard distance > 0, limit > 0 else { return 0 }
        return limit * (1 - 1 / (distance * 0.55 / limit + 1))
    }
}

struct NotchPull: Equatable {
    static let threshold: CGFloat = 28
    static let limit: CGFloat = 30

    enum Outcome: Equatable {
        case none
        case open
        case close
    }

    private(set) var active = false
    private(set) var expanded = false
    private(set) var distance: CGFloat = 0
    private(set) var armed = false

    var stretch: CGFloat {
        let pulled = expanded ? -distance : distance
        let amount = RubberBand.stretch(pulled, limit: Self.limit)
        return expanded ? -amount : amount
    }

    mutating func begin(expanded: Bool) {
        active = true
        self.expanded = expanded
        distance = 0
        armed = false
    }

    @discardableResult
    mutating func move(fingersDown delta: CGFloat) -> Bool {
        guard active else { return false }
        distance += delta
        let pulled = expanded ? -distance : distance
        let nowArmed = pulled >= Self.threshold
        defer { armed = nowArmed }
        return nowArmed && !armed
    }

    mutating func end() -> Outcome {
        defer { self = NotchPull() }
        guard active, armed else { return .none }
        return expanded ? .close : .open
    }
}

enum NotchHaptics {
    static var enabled = true

    enum Kind {
        case open
        case snap
        case done
    }

    static func play(_ kind: Kind) {
        guard enabled else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch kind {
        case .open: pattern = .generic
        case .snap: pattern = .alignment
        case .done: pattern = .levelChange
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

enum NotchLockPhase: Equatable {
    case locked
    case unlocked

    static let unlockedShowsFor: TimeInterval = 1.8
}

struct NotchOnboarding: Equatable {
    struct Page: Equatable {
        let symbol: String
        let title: String
        let text: String
    }

    static let doneKey = "OsXLandNotchOnboardingDone"

    static let pages: [Page] = [
        Page(symbol: "sparkles", title: "Welcome to OsXLand",
             text: "This notch shows your workspace, what's playing, calls, recordings, downloads and timers."),
        Page(symbol: "cursorarrow.motionlines", title: "Open it",
             text: "Point at the notch, or swipe down on it with two fingers. Swipe up to close it."),
        Page(symbol: "tray.and.arrow.down.fill", title: "Drop files on it",
             text: "The left half sends them by AirDrop. The right half keeps them in the tray until you drag them out."),
        Page(symbol: "timer", title: "Timers",
             text: "Start one from the open notch, or with osxlandctl timer 25m in a terminal."),
        Page(symbol: "slider.horizontal.3", title: "Make it yours",
             text: "Every keybind and setting lives in ~/.config/osxland. osxlandctl help lists the commands."),
    ]

    private(set) var page = 0

    var current: Page { Self.pages[page] }
    var isLast: Bool { page == Self.pages.count - 1 }

    mutating func next() -> Bool {
        guard !isLast else { return false }
        page += 1
        return true
    }

    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: doneKey)
    }

    static func markDone(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: doneKey)
    }
}
