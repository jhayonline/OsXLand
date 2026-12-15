import Cocoa

enum WindowCornerRadius {
    static var global: CGFloat { UserConfig.shared.windowCornerRadius }

    static func resolve(for wid: CGWindowID) -> CGFloat { global }
}
