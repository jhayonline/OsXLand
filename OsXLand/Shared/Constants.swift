import AppKit

enum Constants {
    static let workspaceCount = 10
    static let workspaceRange = 1...workspaceCount

    static let interfaceWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
}
