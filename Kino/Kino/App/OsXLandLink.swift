import AppKit

enum FullScreenStep: Equatable {
    case native, fillTile, restoreTile

    init(isNative: Bool, isTiling: Bool, fillsScreen: Bool, wasFilled: Bool) {
        if isNative || !isTiling { self = .native }
        else if fillsScreen { self = wasFilled ? .restoreTile : .native }
        else { self = .fillTile }
    }

    static func fills(_ frame: CGRect, _ area: CGRect) -> Bool {
        frame.width >= area.width * 0.9 && frame.height >= area.height * 0.9
    }
}
