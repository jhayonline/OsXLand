import Foundation

enum ControlReports {
    struct Status: Equatable {
        var tiling: Bool
        var accessibility: Bool
        var config: XenithConfigOutcome?
        var configDirectory: String
        var xenith: String?
        var commandLineTools: Bool
        var updates: String
    }

    static func version(_ info: [String: Any], bundleID: String) -> String {
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var line = "OsXLand \(short) (build \(build)) \(bundleID)"
        if let revision = info["OsXLandSourceRevision"] as? String, !revision.isEmpty, revision != "unknown" {
            line += " revision \(revision)"
        }
        return line
    }

    static func status(_ status: Status) -> ControlReply {
        let lines = [
            "tiling: \(status.tiling ? "on" : "paused")",
            "accessibility: " + (status.accessibility
                ? "granted" : "missing: System Settings → Privacy & Security → Accessibility"),
            "config: " + configLine(status.config, directory: status.configDirectory),
            "xenith: " + (status.xenith ?? "missing: brew install jhayonline/xenith/xenith"),
            "command line tools: " + (status.commandLineTools ? "installed" : "missing: xcode-select --install"),
            "updates: \(status.updates)",
        ]
        let healthy = status.accessibility && status.xenith != nil && status.commandLineTools
            && { if case .loaded = status.config { return true } else { return false } }()
        return ControlReply(ok: healthy, output: lines.joined(separator: "\n"))
    }

    static func reload(_ outcome: XenithConfigOutcome, directory: String) -> ControlReply {
        switch outcome {
        case .loaded(let settings, let problems):
            let head = "config applied: \(settings.keybinds.count) binds"
            return .success(([head] + problems.map { "problem: \($0)" }).joined(separator: "\n"))
        default:
            return .failure(configLine(outcome, directory: directory))
        }
    }

    private static func configLine(_ outcome: XenithConfigOutcome?, directory: String) -> String {
        switch outcome {
        case nil: return "loading"
        case .absent: return "none: write \(directory)/src/main.xen (see docs/config.md)"
        case .xenithMissing: return "not loaded: Xenith is not installed"
        case .failed(let message): return "not applied, the last good config stays: \(message)"
        case .loaded(let settings, let problems):
            return "applied, \(settings.keybinds.count) binds"
                + (problems.isEmpty ? "" : ", \(problems.count) problem\(problems.count == 1 ? "" : "s")")
        }
    }
}
