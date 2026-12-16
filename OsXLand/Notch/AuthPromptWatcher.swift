import AppKit

struct AuthPromptWindow: Equatable {
    let owner: String?
    let layer: Int
    let alpha: Double

    static let owners: Set<String> = ["coreautha", "SecurityAgent"]

    var isPrompt: Bool {
        guard let owner else { return false }
        return Self.owners.contains(owner) && layer > 0 && alpha > 0
    }

    init(owner: String?, layer: Int, alpha: Double) {
        self.owner = owner
        self.layer = layer
        self.alpha = alpha
    }

    init(_ info: [String: Any]) {
        owner = info[kCGWindowOwnerName as String] as? String
        layer = info[kCGWindowLayer as String] as? Int ?? 0
        alpha = info[kCGWindowAlpha as String] as? Double ?? 1
    }
}

final class AuthPromptWatcher {
    static let interval: TimeInterval = 0.5

    private var timer: Timer?
    private(set) var showing = false
    var onChange: (Bool) -> Void = { _ in }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        hyprLog(.notice, .notch, "watching for Touch ID and password prompts")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if showing {
            showing = false
            onChange(false)
        }
    }

    private func sample() {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let now = list.contains { AuthPromptWindow($0).isPrompt }
        guard now != showing else { return }
        showing = now
        hyprLog(.notice, .notch, "authentication prompt \(now ? "shown" : "closed")")
        onChange(now)
    }
}
