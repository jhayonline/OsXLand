import ApplicationServices

enum WindowAdmissionFilter {
    static let quickLookSubrole = "Quick Look"

    static let quickLookLayers: Set<Int> = [
        Int(CGWindowLevelForKey(.normalWindow)),
        Int(CGWindowLevelForKey(.floatingWindow)),
    ]

    static let modalPanelLayer = Int(CGWindowLevelForKey(.modalPanelWindow))

    static let walkedLayers: Set<Int> = quickLookLayers.union([modalPanelLayer])

    static let deniedSubroles: Set<String> = ["AXUnknown", "AXSiriUIAffordance"]

    static let minimumPopUpSide: CGFloat = CornerMarkGeometry.smallestMarkedSide

    static func popUpLayers(isRegularApp: Bool) -> Set<Int> {
        isRegularApp ? walkedLayers : [Int(CGWindowLevelForKey(.normalWindow))]
    }

    enum DropReason: String, Equatable {
        case role
        case subrole
        case modal
        case fullScreen
        case noVisibleWindow
        case tooSmall
        case layer
    }

    enum Verdict: Equatable {
        case standard
        case quickLookPanel
        case popUp
        case dropped(DropReason)
    }

    struct CGWindowFacts: Equatable {
        let layer: Int
        let alpha: CGFloat
        var size: CGSize = CGSize(width: 1000, height: 1000)
    }

    static func isQuickLookSubrole(_ subrole: String?) -> Bool {
        subrole == quickLookSubrole
    }

    static func classify(role: String?,
                         subrole: String?,
                         isModal: Bool,
                         isRegularApp: Bool = true,
                         isFullScreen: () -> Bool,
                         cgWindow: () -> CGWindowFacts?,
                         isResizable: () -> Bool? = { false }) -> Verdict {
        guard role == kAXWindowRole as String else { return .dropped(.role) }
        if isQuickLookSubrole(subrole) {
            if isModal { return .dropped(.modal) }
            if isFullScreen() { return .dropped(.fullScreen) }
            guard let cg = cgWindow(), quickLookLayers.contains(cg.layer), cg.alpha > 0.01 else {
                return .dropped(.noVisibleWindow)
            }
            return .quickLookPanel
        }
        let standardSubrole = subrole == nil || subrole == kAXStandardWindowSubrole as String
        if isRegularApp, !isModal, standardSubrole { return .standard }
        if let subrole, deniedSubroles.contains(subrole) { return .dropped(.subrole) }
        guard let cg = cgWindow(), cg.alpha > 0.01 else { return .dropped(.noVisibleWindow) }
        guard cg.size.width >= minimumPopUpSide, cg.size.height >= minimumPopUpSide else {
            return .dropped(.tooSmall)
        }
        guard popUpLayers(isRegularApp: isRegularApp).contains(cg.layer) else { return .dropped(.layer) }
        if !isRegularApp, !isModal, standardSubrole, cg.layer == Int(CGWindowLevelForKey(.normalWindow)),
           isResizable() != false {
            return .standard
        }
        return .popUp
    }
}
