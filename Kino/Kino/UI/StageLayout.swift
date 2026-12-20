import CoreGraphics

struct StageLayout: Equatable {
    let picture: CGRect
    let before: CGRect
    let after: CGRect
    let barsAreHorizontal: Bool

    init(stage: CGSize, video: CGSize, fills: Bool) {
        guard stage.width > 0, stage.height > 0, video.width > 0, video.height > 0 else {
            (picture, before, after, barsAreHorizontal) = (CGRect(origin: .zero, size: stage), .zero, .zero, true)
            return
        }
        let across = stage.width / video.width, down = stage.height / video.height
        let scale = fills ? max(across, down) : min(across, down)
        var size = CGSize(width: (video.width * scale).rounded(), height: (video.height * scale).rounded())
        if abs(size.width - stage.width) <= 2 { size.width = stage.width }
        if abs(size.height - stage.height) <= 2 { size.height = stage.height }
        let origin = CGPoint(x: ((stage.width - size.width) / 2).rounded(.down), y: ((stage.height - size.height) / 2).rounded(.down))
        picture = CGRect(origin: origin, size: size)
        barsAreHorizontal = size.height < stage.height
        if barsAreHorizontal {
            before = CGRect(x: 0, y: 0, width: stage.width, height: max(0, picture.minY))
            after = CGRect(x: 0, y: picture.maxY, width: stage.width, height: max(0, stage.height - picture.maxY))
        } else {
            before = CGRect(x: 0, y: 0, width: max(0, picture.minX), height: stage.height)
            after = CGRect(x: picture.maxX, y: 0, width: max(0, stage.width - picture.maxX), height: stage.height)
        }
    }

    var hasBars: Bool { before.width * before.height + after.width * after.height > 0 }
}

enum ControlSize: Equatable {
    case line, stacked, full

    var height: CGFloat {
        switch self {
        case .line: 56
        case .stacked: 100
        case .full: 68
        }
    }

    init(_ size: CGSize) {
        if size.width < 340 || size.height < 190 { self = .line }
        else if size.width < 660 { self = .stacked }
        else { self = .full }
    }
}
