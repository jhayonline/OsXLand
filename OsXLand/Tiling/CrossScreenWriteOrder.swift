import CoreGraphics

enum CrossScreenWriteOrder: CustomStringConvertible {
    case sizeFirst(source: String)
    case positionFirstParked
    case positionFirst(tooSmallSource: String)
    case stagedInPlace(source: String)

    var description: String {
        switch self {
        case let .sizeFirst(source): return "size-first (fits source \(source))"
        case .positionFirstParked: return "position-first (parked)"
        case let .positionFirst(source): return "position-first (does not fit source \(source))"
        case let .stagedInPlace(source):
            return "staged in place (hangs off source \(source) from where it stands)"
        }
    }

    struct Source {
        let name: String
        let fullFrame: CGRect
        let usableFrame: CGRect
    }

    static func decide(from original: CGRect, targetSize: CGSize, source: Source?,
                       sizeSlack: CGFloat) -> CrossScreenWriteOrder {
        guard let source, original.isSubstantiallyVisible(on: source.fullFrame) else {
            return .positionFirstParked
        }
        guard targetSize.width <= source.usableFrame.width + sizeSlack,
              targetSize.height <= source.usableFrame.height + sizeSlack else {
            return .positionFirst(tooSmallSource: source.name)
        }
        return .sizeFirst(source: source.name)
    }

    static func crossingSize(from original: CGSize, to target: CGSize) -> CGSize? {
        let size = CGSize(width: min(original.width, target.width),
                          height: min(original.height, target.height))
        return size == original ? nil : size
    }

    static func sourceStagingOrigin(from original: CGRect, targetSize: CGSize,
                                    source: CGRect) -> CGPoint {
        func pulledIn(_ origin: CGFloat, length: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
            max(lower, min(origin, upper - length))
        }
        return CGPoint(
            x: pulledIn(original.minX, length: max(original.width, targetSize.width),
                        min: source.minX, max: source.maxX),
            y: pulledIn(original.minY, length: max(original.height, targetSize.height),
                        min: source.minY, max: source.maxY))
    }

    static func decideInPlace(from original: CGRect, targetSize: CGSize, source: Source?,
                              sizeSlack: CGFloat) -> CrossScreenWriteOrder? {
        guard let source, original.isSubstantiallyVisible(on: source.fullFrame),
              targetSize.width <= source.fullFrame.width + sizeSlack,
              targetSize.height <= source.fullFrame.height + sizeSlack else { return nil }
        let hangsRight = original.minX + targetSize.width > source.usableFrame.maxX + sizeSlack
        let hangsBelow = original.minY + targetSize.height > source.usableFrame.maxY + sizeSlack
        return hangsRight || hangsBelow ? .stagedInPlace(source: source.name) : nil
    }
}

struct CrossingWrites: Equatable {
    var positionFirst: Set<CGWindowID> = []
    var staging: [CGWindowID: CGPoint] = [:]
    var crossingSizes: [CGWindowID: CGSize] = [:]
    var inPlaceStaging: [CGWindowID: CGPoint] = [:]

    var isEmpty: Bool { positionFirst.isEmpty && inPlaceStaging.isEmpty }

    mutating func merge(_ other: CrossingWrites) {
        positionFirst.formUnion(other.positionFirst)
        staging.merge(other.staging, uniquingKeysWith: { first, _ in first })
        crossingSizes.merge(other.crossingSizes, uniquingKeysWith: { first, _ in first })
        inPlaceStaging.merge(other.inPlaceStaging, uniquingKeysWith: { first, _ in first })
    }
}
