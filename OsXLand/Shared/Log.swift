import Foundation
import os

enum LogLevel: Int, Comparable {
    case debug = 0, info, notice, warning, error, fault
    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .debug:   return "debug"
        case .info:    return "info"
        case .notice:  return "notice"
        case .warning: return "warning"
        case .error:   return "error"
        case .fault:   return "fault"
        }
    }
}

enum LogCategory: String, CaseIterable {
    case orchestration, state, focus, tiling, workspace, discovery
    case input, mouse, drag, hotkey, floating
    case ui, border, dimming, overlay
    case config, persistence, migration, sync
    case lifecycle, accessibility, space, display
    case notch
}

private let subsystem = Bundle.main.bundleIdentifier ?? "com.jhayonline.OsXLand"

private let loggers: [LogCategory: Logger] = Dictionary(
    uniqueKeysWithValues: LogCategory.allCases.map {
        ($0, Logger(subsystem: subsystem, category: $0.rawValue))
    }
)

enum LogConfig {
    static var traceMinimum: LogLevel = .debug
    static var enabledCategories: Set<LogCategory> = Set(LogCategory.allCases)

    static var verboseInRelease: Bool {
        UserDefaults.standard.bool(forKey: "OsXLandVerboseLogging")
    }

    static let frameWriteTraceKey = "OsXLandFrameWriteTrace"
    static var frameWriteTrace: Bool {
        UserDefaults.standard.bool(forKey: frameWriteTraceKey)
    }

    #if DEBUG
    static var persistentFileLog = true
    #else
    static var persistentFileLog: Bool { verboseInRelease }
    #endif
}

#if DEBUG
var hyprLogTap: ((LogLevel, LogCategory, String) -> Void)? {
    get { hyprLogTapLock.lock(); defer { hyprLogTapLock.unlock() }; return hyprLogTapStorage }
    set { hyprLogTapLock.lock(); defer { hyprLogTapLock.unlock() }; hyprLogTapStorage = newValue }
}
private let hyprLogTapLock = NSLock()
private var hyprLogTapStorage: ((LogLevel, LogCategory, String) -> Void)?

private func tapLogLine(_ level: LogLevel, _ category: LogCategory, _ line: () -> String) {
    hyprLogTapLock.lock()
    defer { hyprLogTapLock.unlock() }
    hyprLogTapStorage?(level, category, line())
}
#endif

func hyprLog(_ level: LogLevel = .debug,
             _ category: LogCategory,
             _ message: @autoclosure () -> String) {
    var rendered: String?
    if LogConfig.persistentFileLog {
        let m = message()
        rendered = m
        DebugLogFile.shared.append(level: level, category: category, message: m)
    }
    #if DEBUG
    if hyprLogTap != nil {
        let m = rendered ?? message()
        rendered = m
        tapLogLine(level, category) { m }
    }
    #endif

    if level >= .notice {
        let m = rendered ?? message()
        let logger = loggers[category]!
        switch level {
        case .notice:  logger.notice("\(m, privacy: .public)")
        case .warning: logger.warning("\(m, privacy: .public)")
        case .error:   logger.error("\(m, privacy: .public)")
        case .fault:   logger.fault("\(m, privacy: .public)")
        default:       break
        }
        return
    }
    #if DEBUG
    let allowed = level >= LogConfig.traceMinimum && LogConfig.enabledCategories.contains(category)
    if allowed {
        let m = rendered ?? message()
        loggers[category]!.debug("\(m, privacy: .public)")
    }
    #else
    if LogConfig.verboseInRelease && LogConfig.enabledCategories.contains(category) {
        let m = rendered ?? message()
        loggers[category]!.debug("\(m, privacy: .public)")
    }
    #endif
}
