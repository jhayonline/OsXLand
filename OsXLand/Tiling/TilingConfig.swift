import Foundation

enum TilingConfig {
    static let defaultGap: CGFloat = 8
    static let defaultOuterPadding: CGFloat = 8

    static let defaultMaxDepth: Int = 3

    static let minSlotDimension: CGFloat = 500

    static let minRatio: CGFloat = 0.15
    static let maxRatio: CGFloat = 0.85
    static let defaultRatio: CGFloat = 0.5

    static let manualResizeRatioTolerance: CGFloat = 0.01

    static let resizeStep: CGFloat = 0.05

    static let minSizeConflictSlackPx: CGFloat = 5

    static let lowerMinSizeAcceptedDeltaPx: CGFloat = 10

    static let usableMinSizeMaxPx: CGFloat = 10000

    static let frameToleranceXPx: CGFloat = 20

    static let dragThresholdPx: CGFloat = 8

    static let rectComparisonSlackPx: CGFloat = 1
}
