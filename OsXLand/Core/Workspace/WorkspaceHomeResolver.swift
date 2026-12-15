import Foundation

enum WorkspaceHomeResolver {
    struct Resolution: Equatable {
        let homes: [Int]
        let mappingIgnored: Bool
    }

    static func owners(_ mapping: [String: [Int]], among names: [String]? = nil,
                       workspaceCount: Int = Constants.workspaceCount) -> (owners: [Int: String], duplicates: [Int]) {
        let present = names.map(Set.init)
        var owners: [Int: String] = [:]
        var duplicates: Set<Int> = []
        for name in mapping.keys.sorted() where present?.contains(name) ?? true {
            for n in Set(mapping[name] ?? []) where (1...workspaceCount).contains(n) {
                if owners[n] == nil { owners[n] = name } else { duplicates.insert(n) }
            }
        }
        return (owners, duplicates.sorted())
    }

    static func resolve(enabledNames: [String], mapping: [String: [Int]],
                        workspaceCount: Int = Constants.workspaceCount) -> Resolution {
        let count = enabledNames.count
        guard count > 0 else { return Resolution(homes: [], mappingIgnored: false) }
        let formula = (1...workspaceCount).map { ($0 - 1) % count }
        let owners = owners(mapping, among: enabledNames, workspaceCount: workspaceCount).owners
        guard !owners.isEmpty else { return Resolution(homes: formula, mappingIgnored: false) }

        let homes = (1...workspaceCount).map { n in
            owners[n].flatMap { enabledNames.firstIndex(of: $0) } ?? formula[n - 1]
        }
        if Set(homes).count < min(count, workspaceCount) {
            return Resolution(homes: formula, mappingIgnored: true)
        }
        return Resolution(homes: homes, mappingIgnored: false)
    }

    static func setting(_ workspaces: Set<Int>, for name: String,
                        in mapping: [String: [Int]],
                        connected: Set<String>? = nil) -> [String: [Int]] {
        var next = mapping
        for (other, numbers) in mapping where connected?.contains(other) ?? true {
            next[other] = numbers.filter { !workspaces.contains($0) }
        }
        next[name] = workspaces.sorted()
        return next.filter { !$0.value.isEmpty }
    }

    static func displaySet(_ connectedNames: [String]) -> [String] {
        connectedNames.sorted()
    }

    static func mapping(forDisplays connectedNames: [String],
                        perSet: [DisplaySetWorkspaces],
                        fallback: [String: [Int]]) -> [String: [Int]] {
        let key = displaySet(connectedNames)
        return perSet.first { displaySet($0.displays) == key }?.workspaceMonitors ?? fallback
    }

    static func editing(_ workspaces: Set<Int>, for name: String,
                        connectedNames: [String],
                        perSet: [DisplaySetWorkspaces],
                        fallback: [String: [Int]]) -> [DisplaySetWorkspaces]? {
        let current = mapping(forDisplays: connectedNames, perSet: perSet, fallback: fallback)
        guard Set(current[name] ?? []) != workspaces else { return nil }
        let connected = Set(connectedNames)
        let key = displaySet(connectedNames)
        var next = perSet
        if let index = next.firstIndex(where: { displaySet($0.displays) == key }) {
            next[index].workspaceMonitors = setting(workspaces, for: name, in: next[index].workspaceMonitors,
                                                    connected: connected)
        } else {
            let seed = fallback.filter { connected.contains($0.key) }
            next.append(DisplaySetWorkspaces(
                displays: key,
                workspaceMonitors: setting(workspaces, for: name, in: seed, connected: connected)))
        }
        return next
    }
}
