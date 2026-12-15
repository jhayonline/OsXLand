struct ScratchpadID: Hashable, Comparable, CustomStringConvertible {
    let workspace: Int

    static let main = ScratchpadID(unchecked: 0)
    static let firstCustom = 101

    init?(workspace: Int) {
        guard Self.isScratchpad(workspace) else { return nil }
        self.workspace = workspace
    }

    private init(unchecked workspace: Int) {
        self.workspace = workspace
    }

    static func isScratchpad(_ workspace: Int) -> Bool {
        workspace == main.workspace || workspace >= firstCustom
    }

    var isMain: Bool { self == .main }

    var ownsWholeApps: Bool { !isMain }

    static func < (lhs: ScratchpadID, rhs: ScratchpadID) -> Bool { lhs.workspace < rhs.workspace }

    var description: String { isMain ? "main" : "scratchpad \(workspace)" }
}
