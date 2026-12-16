import Foundation

struct NotchTimerState: Equatable {
    static let presets: [TimeInterval] = [60, 5 * 60, 10 * 60, 25 * 60]
    static let longest: TimeInterval = 24 * 3600

    let start: Date
    let duration: TimeInterval

    var end: Date { start.addingTimeInterval(duration) }

    func remaining(at now: Date) -> TimeInterval {
        max(0, duration - now.timeIntervalSince(start))
    }

    func progress(at now: Date) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, now.timeIntervalSince(start) / duration))
    }

    func adding(_ seconds: TimeInterval) -> NotchTimerState {
        NotchTimerState(start: start, duration: min(Self.longest, duration + seconds))
    }

    func clockText(at now: Date) -> String {
        RecordingClock.text(elapsed: remaining(at: now).rounded(.up))
    }
}

enum TimerDuration {
    static func parse(_ text: String) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !value.isEmpty else { return nil }
        if let minutes = Double(value) { return valid(minutes * 60) }
        let clock = value.split(separator: ":", omittingEmptySubsequences: false)
        if clock.count == 2 || clock.count == 3 {
            let parts = clock.compactMap { Int($0) }
            guard parts.count == clock.count, parts.allSatisfy({ $0 >= 0 }),
                  parts.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
            let seconds = parts.reduce(0) { $0 * 60 + $1 }
            return valid(TimeInterval(seconds))
        }
        var total: TimeInterval = 0
        var number = ""
        var sawUnit = false
        for character in value {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            guard let amount = Double(number) else { return nil }
            switch character {
            case "h": total += amount * 3600
            case "m": total += amount * 60
            case "s": total += amount
            default: return nil
            }
            number = ""
            sawUnit = true
        }
        guard number.isEmpty, sawUnit else { return nil }
        return valid(total)
    }

    static func describe(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) h") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if rest > 0 || parts.isEmpty { parts.append("\(rest) s") }
        return parts.joined(separator: " ")
    }

    private static func valid(_ seconds: TimeInterval) -> TimeInterval? {
        seconds >= 1 && seconds <= NotchTimerState.longest ? seconds : nil
    }
}
