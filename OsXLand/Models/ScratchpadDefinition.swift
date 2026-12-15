import Foundation

struct ScratchpadDefinition: Codable, Equatable, Identifiable {
    let id: Int
    var name: String

    static let blankName = "Scratchpad"

    static func defaultName(for id: Int) -> String {
        "Scratchpad \(id - ScratchpadID.firstCustom + 1)"
    }

    static func savedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? blankName : trimmed
    }
}

enum ScratchpadConfig {
    static func referencedIDs(rules: [WindowRule], keybinds: [Keybind]) -> [Int] {
        var ids = Set(rules.map(\.workspace).filter { $0 >= ScratchpadID.firstCustom })
        for bind in keybinds {
            if case .toggleCustomScratchpad(let id) = bind.action { ids.insert(id) }
        }
        return ids.sorted()
    }

    static func reconcile(definitions: [ScratchpadDefinition], rules: [WindowRule],
                          keybinds: [Keybind]) -> [ScratchpadDefinition] {
        let known = Set(definitions.map(\.id))
        let missing = referencedIDs(rules: rules, keybinds: keybinds).filter { !known.contains($0) }
        guard !missing.isEmpty else { return definitions }
        hyprLog(.notice, .config, "rebuilt scratchpads with no definition: \(missing)")
        return definitions + missing.map { ScratchpadDefinition(id: $0, name: ScratchpadDefinition.defaultName(for: $0)) }
    }

    static func nextID(definitions: [ScratchpadDefinition], rules: [WindowRule],
                       keybinds: [Keybind]) -> Int {
        let used = definitions.map(\.id) + referencedIDs(rules: rules, keybinds: keybinds)
        return max(ScratchpadID.firstCustom - 1, used.max() ?? 0) + 1
    }

    static func isScratchpadKey(_ bind: Keybind) -> Bool {
        if case .toggleCustomScratchpad = bind.action { return true }
        return false
    }
}
