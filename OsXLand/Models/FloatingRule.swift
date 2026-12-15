import Foundation

struct FloatingRule: Codable, Equatable, Hashable, Identifiable {
    enum Action: String, Codable, CaseIterable {
        case float, tile
    }

    enum Match: Equatable, Hashable {
        case titleIs(String)
        case titleContains(String)
    }

    let bundleID: String
    var action: Action
    var match: Match?

    var id: String { "\(bundleID)|\(match.map(Self.key) ?? "app")" }

    static func matches(_ match: Match, title: String?) -> Bool {
        switch match {
        case let .titleIs(text):
            return title == text
        case let .titleContains(text):
            guard let title, !text.isEmpty else { return false }
            return title.range(of: text, options: .caseInsensitive) != nil
        }
    }

    private static func key(_ match: Match) -> String {
        switch match {
        case let .titleIs(text): return "titleIs:\(text)"
        case let .titleContains(text): return "titleContains:\(text)"
        }
    }
}

extension FloatingRule.Match: Codable {
    private enum Key: String, CodingKey {
        case titleIs, titleContains
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let all = try decoder.container(keyedBy: AnyKey.self).allKeys
        let c = try decoder.container(keyedBy: Key.self)
        guard all.count == 1, let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "match needs exactly one known criterion"))
        }
        switch key {
        case .titleIs, .titleContains:
            let text = try c.decode(String.self, forKey: key)
            guard !text.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "empty title")
            }
            self = key == .titleIs ? .titleIs(text) : .titleContains(text)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case let .titleIs(text): try c.encode(text, forKey: .titleIs)
        case let .titleContains(text): try c.encode(text, forKey: .titleContains)
        }
    }
}

extension FloatingRule {
    private enum CodingKeys: String, CodingKey {
        case bundleID, action, match
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bundleID = try c.decode(String.self, forKey: .bundleID)
        guard !bundleID.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .bundleID, in: c, debugDescription: "empty bundle id")
        }
        self.bundleID = bundleID
        self.action = try c.decode(Action.self, forKey: .action)
        if c.contains(.match), try c.decodeNil(forKey: .match) {
            throw DecodingError.dataCorruptedError(forKey: .match, in: c, debugDescription: "null match")
        }
        self.match = try c.decodeIfPresent(Match.self, forKey: .match)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bundleID, forKey: .bundleID)
        try c.encode(action, forKey: .action)
        try c.encodeIfPresent(match, forKey: .match)
    }
}

enum FloatingRuleVerdict: Equatable {
    case float(FloatingRule?)
    case tile(FloatingRule)

    var floats: Bool {
        if case .float = self { return true }
        return false
    }

    var rule: FloatingRule? {
        switch self {
        case let .float(rule): return rule
        case let .tile(rule): return rule
        }
    }

    var isWindowKind: Bool { rule?.match != nil }
}

struct FloatingRuleBook: Equatable {
    var rules: [FloatingRule] = []
    var excludedBundleIDs: Set<String> = []

    static let empty = FloatingRuleBook()

    func verdict(bundleID: String?, title: () -> String?) -> FloatingRuleVerdict? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        var readTitle: String??
        for rule in rules where rule.bundleID == bundleID {
            guard let match = rule.match else { continue }
            if readTitle == nil { readTitle = .some(title()) }
            guard FloatingRule.matches(match, title: readTitle ?? nil) else { continue }
            return rule.action == .float ? .float(rule) : .tile(rule)
        }
        if excludedBundleIDs.contains(bundleID) { return .float(nil) }
        if let appRule = rules.first(where: { $0.bundleID == bundleID && $0.match == nil }) {
            return appRule.action == .float ? .float(appRule) : .tile(appRule)
        }
        return nil
    }

    func hasTitleRules(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return rules.contains { $0.bundleID == bundleID && $0.match != nil }
    }
}

extension FloatingRule {
    static func capture(bundleID: String?, title: String?, action: Action) -> FloatingRule? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return FloatingRule(bundleID: bundleID, action: action, match: .titleIs(title))
    }

    static func upserting(_ rule: FloatingRule, into rules: [FloatingRule]) -> [FloatingRule] {
        var out = rules
        if let index = out.firstIndex(where: { $0.bundleID == rule.bundleID && $0.match == rule.match }) {
            out[index] = rule
        } else if let first = out.firstIndex(where: { $0.bundleID == rule.bundleID }) {
            out.insert(rule, at: first)
        } else {
            out.append(rule)
        }
        return out
    }

    var matchDescription: String {
        switch match {
        case nil: return "All windows"
        case let .titleIs(text)?: return "Windows titled “\(text)”"
        case let .titleContains(text)?: return "Windows with “\(text)” in the title"
        }
    }
}

extension UserConfig {
    var floatingRuleBook: FloatingRuleBook {
        FloatingRuleBook(rules: floatingRules, excludedBundleIDs: excludedBundleIDs)
    }

    func addFloatingRule(_ rule: FloatingRule) {
        if rule.match == nil {
            if rule.action == .float {
                if floatingRules.contains(where: { $0.bundleID == rule.bundleID && $0.match == nil }) {
                    floatingRules.removeAll { $0.bundleID == rule.bundleID && $0.match == nil }
                }
                excludedBundleIDs.insert(rule.bundleID)
                return
            }
            if excludedBundleIDs.contains(rule.bundleID) {
                excludedBundleIDs.remove(rule.bundleID)
            }
        }
        let updated = FloatingRule.upserting(rule, into: floatingRules)
        if updated != floatingRules { floatingRules = updated }
    }

    func replaceFloatingRule(_ old: FloatingRule, with new: FloatingRule) {
        guard old != new else { return }
        if new.match == nil {
            floatingRules.removeAll { $0 == old }
            addFloatingRule(new)
            return
        }
        var rules = floatingRules.filter { $0 == old || !($0.bundleID == new.bundleID && $0.match == new.match) }
        if let index = rules.firstIndex(of: old) {
            rules[index] = new
        } else {
            rules = FloatingRule.upserting(new, into: rules)
        }
        floatingRules = rules
    }

    func addAlwaysFloatApp(_ bundleID: String) {
        addFloatingRule(FloatingRule(bundleID: bundleID, action: .float))
    }

    func removeFloatingRule(decidedBy verdict: FloatingRuleVerdict, bundleID: String) {
        if let rule = verdict.rule {
            floatingRules.removeAll { $0 == rule }
        } else {
            excludedBundleIDs.remove(bundleID)
        }
    }
}

struct FloatingRuleRow: Identifiable, Equatable {
    enum Source: Equatable {
        case neverTile
        case rule(FloatingRule)
    }

    let bundleID: String
    let source: Source

    var id: String {
        switch source {
        case .neverTile: return "\(bundleID)|neverTile"
        case let .rule(rule): return rule.id
        }
    }

    var action: FloatingRule.Action {
        if case let .rule(rule) = source { return rule.action }
        return .float
    }

    var matchDescription: String {
        if case let .rule(rule) = source { return rule.matchDescription }
        return "All windows"
    }

    static func rows(excludedBundleIDs: Set<String>, rules: [FloatingRule]) -> [FloatingRuleRow] {
        let apps = Set(rules.map(\.bundleID)).union(excludedBundleIDs).sorted()
        return apps.flatMap { bundleID -> [FloatingRuleRow] in
            var out: [FloatingRuleRow] = []
            if excludedBundleIDs.contains(bundleID) {
                out.append(FloatingRuleRow(bundleID: bundleID, source: .neverTile))
            }
            let own = rules.filter { $0.bundleID == bundleID }
            out += own.filter { $0.match == nil }.map { FloatingRuleRow(bundleID: bundleID, source: .rule($0)) }
            out += own.filter { $0.match != nil }.map { FloatingRuleRow(bundleID: bundleID, source: .rule($0)) }
            return out
        }
    }
}

extension UserConfig {
    func setAction(_ action: FloatingRule.Action, for row: FloatingRuleRow) {
        guard action != row.action else { return }
        switch row.source {
        case .neverTile:
            addFloatingRule(FloatingRule(bundleID: row.bundleID, action: action))
        case let .rule(rule):
            var changed = rule
            changed.action = action
            replaceFloatingRule(rule, with: changed)
        }
    }

    func remove(_ row: FloatingRuleRow) {
        switch row.source {
        case .neverTile: excludedBundleIDs.remove(row.bundleID)
        case let .rule(rule): floatingRules.removeAll { $0 == rule }
        }
    }
}
