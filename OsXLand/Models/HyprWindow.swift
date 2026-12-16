import Cocoa

private let kCPSUserGenerated: UInt32 = 0x200

class HyprWindow: Equatable, Hashable {
    let element: AXUIElement
    let windowID: CGWindowID
    let ownerPID: pid_t

    var isFloating: Bool = false

    var cachedFrame: CGRect? {
        didSet {
            Self.frameStampCounter &+= 1
            cachedFrameStamp = Self.frameStampCounter
        }
    }

    private(set) var cachedFrameStamp: UInt64 = 0
    private static var frameStampCounter: UInt64 = 0

    func adoptNewerCachedFrame(from other: HyprWindow?) {
        guard let other, other !== self, other.cachedFrameStamp > cachedFrameStamp else { return }
        cachedFrame = other.cachedFrame
    }

    var observedMinSize: CGSize?

    var minSizeProvenance: MinSizeProvenance = .seeded

    static let aspectRatioBundleIDs: Set<String> = [
        "org.videolan.vlc",
        "com.apple.QuickTimePlayerX",
        "com.colliderli.iina",
        "io.mpv",
    ]

    var keepsAspectRatio: Bool { bundleID.map(Self.aspectRatioBundleIDs.contains) ?? false }

    var aspectFitTake: AspectFitTake?

    var bundleID: String?

    var isQuickLookPanel = false

    struct PopUp: Equatable {
        let subrole: String?
        let isModal: Bool
        let layer: Int

        var staysAbove: Bool {
            isModal || layer != 0 || subrole == "AXFloatingWindow" || subrole == "AXSystemFloatingWindow"
        }
    }

    var popUp: PopUp?
    var isPopUpWindow: Bool { popUp != nil }

    var isStillModal: Bool {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXModalAttribute as CFString, &value) == .success else {
            return false
        }
        return (value as? NSNumber)?.boolValue ?? false
    }

    static var modalHolder: ((HyprWindow) -> HyprWindow?)?

    private func leftToModal(_ what: String) -> Bool {
        guard let holder = Self.modalHolder?(self) else { return false }
        let app = NSRunningApplication(processIdentifier: ownerPID)
        let active = app?.isActive ?? false
        if !active {
            Self.activationObserver?(ownerPID)
            app?.activate(options: [.activateIgnoringOtherApps])
        }
        hyprLog(.notice, .focus, "\(what)(\(windowID)) left to macOS: modal \(holder.windowID) holds pid \(ownerPID)"
                + (active ? "" : "; app activated"))
        return true
    }

    static let filePanelIdentifiers: Set<String> = ["open-panel", "save-panel"]

    var isFilePanel: Bool {
        get {
            if let filePanelAnswer { return filePanelAnswer }
            var value: AnyObject?
            let error = AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            let read = Self.filePanelRead(error, value: value)
            if read.kept { filePanelAnswer = read.answer }
            return read.answer
        }
        set { filePanelAnswer = newValue }
    }
    private var filePanelAnswer: Bool?

    static func filePanelRead(_ error: AXError, value: AnyObject?) -> (answer: Bool, kept: Bool) {
        switch AXFault.classify(error, .read) {
        case .none:
            return ((value as? String).map(filePanelIdentifiers.contains) ?? false, true)
        case .unsupported:
            return (false, true)
        default:
            return (false, false)
        }
    }

    init(element: AXUIElement, windowID: CGWindowID, ownerPID: pid_t) {
        self.element = element
        self.windowID = windowID
        self.ownerPID = ownerPID
    }

    func wasRecreated(as walked: HyprWindow) -> Bool {
        walked !== self && walked.windowID == windowID && walked.ownerPID == ownerPID
            && !CFEqual(element, walked.element)
    }

    func inheritMirrors(from old: HyprWindow) {
        isFloating = old.isFloating
        if observedMinSize == nil {
            observedMinSize = old.observedMinSize
            minSizeProvenance = old.minSizeProvenance
        }
        if bundleID == nil { bundleID = old.bundleID }
        if popUp == nil { popUp = old.popUp }
    }

    var title: String? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
        return value as? String
    }

    var hasCloseButton: Bool? {
        var value: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &value)
        return Self.closeButtonAnswer(error, value: value)
    }

    static func closeButtonAnswer(_ error: AXError, value: AnyObject?) -> Bool? {
        switch AXFault.classify(error, .read) {
        case .none: return value != nil
        case .unsupported: return false
        default: return nil
        }
    }

    func floatingVerdict(_ book: FloatingRuleBook) -> FloatingRuleVerdict? {
        let bundleID = self.bundleID
            ?? NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier
        return book.verdict(bundleID: bundleID, title: { self.title })
    }

    var isFullscreen: Bool { fullScreenState ?? false }

    var fullScreenState: Bool? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
        return Self.fullScreenAnswer(err, value: value)
    }

    static func fullScreenAnswer(_ err: AXError, value: AnyObject?) -> Bool? {
        let fault = AXFault.classify(err, .read)
        if fault == .busy { return nil }
        guard fault == .none, let n = value as? NSNumber else { return false }
        return n.boolValue
    }

    func seedMinimumSize(bundleIdentifier: String?) {
        bundleID = bundleIdentifier
        if let axSize = axMinimumSize() {
            observedMinSize = axSize
            minSizeProvenance = .seeded
            return
        }

        if let bundleIdentifier,
           let heuristic = Self.heuristicMinimumSizes[bundleIdentifier] {
            observedMinSize = heuristic
            minSizeProvenance = .seeded
        }
    }

    func axMinimumSize() -> CGSize? {
        for attribute in ["AXMinimumSize", "AXMinSize"] {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                  let value,
                  CFGetTypeID(value) == AXValueGetTypeID() else { continue }

            let axValue = value as! AXValue
            guard AXValueGetType(axValue) == .cgSize else { continue }

            var size = CGSize.zero
            guard AXValueGetValue(axValue, .cgSize, &size) else { continue }
            guard size.width > 0, size.height > 0,
                  size.width.isFinite, size.height.isFinite else { continue }
            return size
        }

        return nil
    }

    var isSizeSettable: Bool? {
        var settable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(
            element, kAXSizeAttribute as CFString, &settable
        )
        guard result == .success else { return nil }
        return settable.boolValue
    }

    var isResizable: Bool? {
        Self.isResizable(sizeSettable: isSizeSettable, declared: { DeclaredSizeLimits.read(windowID) })
    }

    static func isResizable(sizeSettable: Bool?, declared: () -> DeclaredSizeLimits?) -> Bool? {
        guard sizeSettable == true else { return sizeSettable }
        return declared()?.isFixedSize != true
    }

    private static let heuristicMinimumSizes: [String: CGSize] = [
        "com.apple.Safari": CGSize(width: 420, height: 300),
        "com.google.Chrome": CGSize(width: 500, height: 340),
        "company.thebrowser.dia": CGSize(width: 500, height: 446),
        "com.apple.finder": CGSize(width: 420, height: 300),
        "com.apple.Terminal": CGSize(width: 400, height: 260),
        "com.anthropic.claudefordesktop": CGSize(width: 600, height: 420),
        "com.apple.MobileSMS": CGSize(width: 520, height: 360),
        "com.apple.FaceTime": CGSize(width: 620, height: 460),
        "com.spotify.client": CGSize(width: 640, height: 420),
        "com.tinyspeck.slackmacgap": CGSize(width: 560, height: 380),
        "com.apple.dt.Xcode": CGSize(width: 700, height: 450),
    ]

    var frame: CGRect? {
        guard let pos = position, let sz = size else { return nil }
        return CGRect(origin: pos, size: sz)
    }

    var position: CGPoint? {
        get {
            readPosition().1
        }
        set {
            guard var point = newValue,
                  let val = AXValueCreate(.cgPoint, &point) else { return }
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, val)
        }
    }

    var size: CGSize? {
        get {
            readSize().1
        }
        set {
            guard var size = newValue,
                  let val = AXValueCreate(.cgSize, &size) else { return }
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, val)
        }
    }

    func setMessagingTimeout(_ timeout: TimeInterval) -> AXError {
        AXUIElementSetMessagingTimeout(element, Float(timeout))
    }

    func writePosition(_ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }
        cachedFrame = nil
        let error = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        if Self.isRefusedWrite(error) {
            FrameSuspects.shared.mark(FrameSuspects.Key(pid: ownerPID, windowID: windowID))
        }
        return error
    }

    func writeSize(_ size: CGSize) -> AXError {
        let error = setSize(size)
        if Self.isRefusedWrite(error) {
            FrameSuspects.shared.mark(FrameSuspects.Key(pid: ownerPID, windowID: windowID))
        }
        guard Self.isRefusedWrite(error) else { return error }
        let resent = Self.resendRefusedSize(size, write: setSize)
        hyprLog(.notice, .tiling, "size write refused: wid=\(windowID) pid=\(ownerPID)"
                + " size=\(Int(size.width))x\(Int(size.height)) — resent after a 1pt nudge: \(resent.rawValue)"
                + " server=\(Self.traced(WindowStacking.bounds(of: windowID)))")
        return resent
    }

    static func isRefusedWrite(_ error: AXError) -> Bool {
        AXFault.classify(error, .write) == .refused
    }

    private static func traced(_ rect: CGRect?) -> String {
        rect.map { "(\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height)))" } ?? "unread"
    }

    private func setSize(_ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }
        cachedFrame = nil
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }

    static func resendRefusedSize(_ size: CGSize, write: (CGSize) -> AXError) -> AXError {
        let nudge = write(CGSize(width: max(size.width - 1, 1), height: size.height))
        guard AXFault.classify(nudge, .write) == .none else { return nudge }
        return write(size)
    }

    func readPosition() -> (AXError, CGPoint?) {
        var value: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value)
        return AXFrameValueDecoder.point(error: error, value: value)
    }

    func readSize() -> (AXError, CGSize?) {
        var value: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value)
        return AXFrameValueDecoder.size(error: error, value: value)
    }

    func beginFrameWrite(timeout: TimeInterval,
                         checkpoint: () -> FrameSizingFailure?) -> AXFrameWriteBatch.BeginResult {
        AXFrameWriteBatch.accessibility.begin(ownerPID: ownerPID, timeout: timeout,
                                              checkpoint: checkpoint)
    }

    func setFrame(_ rect: CGRect, crossMonitor: Bool = true) {
        cachedFrame = nil
        withEnhancedUIDisabled {
            size = rect.size
            position = rect.origin
            if crossMonitor { size = rect.size }
        }
    }

    @discardableResult
    func setPositionOnly(_ point: CGPoint) -> AXError {
        cachedFrame = nil
        var rc: AXError = .success
        withEnhancedUIDisabled {
            rc = writePosition(point)
        }
        return rc
    }

    private func withEnhancedUIDisabled(_ block: () -> Void) {
        let appElement = AXUIElementCreateApplication(ownerPID)
        var prevValue: CFTypeRef?
        let prevRC = AXUIElementCopyAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, &prevValue)
        let wasEnhanced = (prevRC == .success && (prevValue as? Bool) == true)
        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        block()
        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    var center: CGPoint? {
        guard let f = frame else { return nil }
        return CGPoint(x: f.midX, y: f.midY)
    }

    func onScreenFrame(listed: [CGWindowID: CGRect]? = nil) -> CGRect? {
        let server = listed.map { $0[windowID] } ?? windowServerFrame
        guard Self.isUsableServerFrame(server) else { return frame }
        sampleFrameDisagreement()
        return server
    }

    var onScreenCenter: CGPoint? {
        guard let f = onScreenFrame() else { return nil }
        return CGPoint(x: f.midX, y: f.midY)
    }

    var windowServerFrame: CGRect? {
        WindowStacking.bounds(of: windowID)
    }

    static func onScreenFrame(server: CGRect?, ax: CGRect?) -> CGRect? {
        isUsableServerFrame(server) ? server : ax
    }

    static func isUsableServerFrame(_ server: CGRect?) -> Bool {
        guard let server else { return false }
        return server.width > 1 && server.height > 1
    }

    static let frameDisagreementTolerance: CGFloat = 4
    static let frameDisagreementLogInterval: CFAbsoluteTime = 30
    private static var frameDisagreementLogged: [CGWindowID: CFAbsoluteTime] = [:]

    static func framesDisagree(_ a: CGRect, _ b: CGRect) -> Bool {
        let t = frameDisagreementTolerance
        return abs(a.minX - b.minX) > t || abs(a.minY - b.minY) > t
            || abs(a.width - b.width) > t || abs(a.height - b.height) > t
    }

    private static var frameDisagreementSampled: [CGWindowID: CFAbsoluteTime] = [:]

    static func frameDisagreementSampleDue(_ id: CGWindowID, now: CFAbsoluteTime) -> Bool {
        if let last = frameDisagreementSampled[id], now - last < frameDisagreementLogInterval { return false }
        if frameDisagreementSampled.count > 64 {
            frameDisagreementSampled = frameDisagreementSampled.filter { now - $0.value < frameDisagreementLogInterval }
        }
        frameDisagreementSampled[id] = now
        return true
    }

    private func sampleFrameDisagreement() {
        guard Self.frameDisagreementSampleDue(windowID, now: CFAbsoluteTimeGetCurrent()) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Self.noteFrameDisagreement(self.windowID, server: self.windowServerFrame, ax: self.frame)
        }
    }

    private static func noteFrameDisagreement(_ id: CGWindowID, server: CGRect?, ax: CGRect?) {
        guard let server, let ax, framesDisagree(server, ax) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if let last = frameDisagreementLogged[id], now - last < frameDisagreementLogInterval { return }
        if frameDisagreementLogged.count > 64 {
            frameDisagreementLogged = frameDisagreementLogged.filter { now - $0.value < frameDisagreementLogInterval }
        }
        frameDisagreementLogged[id] = now
        hyprLog(.notice, .border, "frame disagreement: wid=\(id) ax=\(ax) windowList=\(server)"
                + "; chrome and pointer follow the window list")
    }

    func raise() {
        if leftToModal("raise") { return }
        Self.activationObserver?(ownerPID)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    static var activationObserver: ((pid_t) -> Void)?

    static let activationCheckDelay: TimeInterval = 0.1
    static var activationCheckMS: Int { Int((activationCheckDelay * 1000).rounded()) }

    func makeMain() {
        if Self.modalHolder?(self) != nil { return }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    func focus() {
        if leftToModal("focus") { return }
        Self.activationObserver?(ownerPID)
        let app = NSRunningApplication(processIdentifier: ownerPID)
        let alreadyActive = app?.isActive ?? false
        let wid = windowID

        let raiseRC = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        let mainRC = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        let focRC = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        hyprLog(.debug, .focus, "focus(\(wid)) ax raise=\(raiseRC.rawValue) main=\(mainRC.rawValue) focused=\(focRC.rawValue) alreadyActive=\(alreadyActive)")

        if !alreadyActive {
            app?.activate(options: [.activateIgnoringOtherApps])
            if let sl = makeFrontAndKeyWithoutRaise() {
                hyprLog(.debug, .focus, "focus(\(wid)) \(sl)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.activationCheckDelay) { [weak app] in
                let nowActive = app?.isActive ?? false
                if !nowActive {
                    hyprLog(.debug, .focus, "focus(\(wid)) activate dropped — app still inactive \(Self.activationCheckMS)ms after activate()")
                } else {
                    hyprLog(.debug, .focus, "focus(\(wid)) activate ok — app flipped active")
                }
            }
            let el = element
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                let r2 = AXUIElementPerformAction(el, kAXRaiseAction as CFString)
                let m2 = AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
                let f2 = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                hyprLog(.debug, .focus, "focus(\(wid)) re-assert raise=\(r2.rawValue) main=\(m2.rawValue) focused=\(f2.rawValue)")
            }
        }
    }

    func focusWithoutRaise() {
        if leftToModal("focusWithoutRaise") { return }
        Self.activationObserver?(ownerPID)
        let wid = windowID

        let mainRC = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        let focRC = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)

        let app = NSRunningApplication(processIdentifier: ownerPID)
        let wasActive = app?.isActive ?? false
        if let app, !wasActive {
            app.activate(options: [.activateIgnoringOtherApps])
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.activationCheckDelay) { [weak app] in
                let nowActive = app?.isActive ?? false
                if !nowActive {
                    hyprLog(.debug, .focus, "focusWithoutRaise(\(wid)) activate dropped — app still inactive \(Self.activationCheckMS)ms after activate()")
                }
            }
        }

        guard let sl = makeFrontAndKeyWithoutRaise() else { return }
        hyprLog(.debug, .focus, "focusWithoutRaise(\(wid)) ax main=\(mainRC.rawValue) focused=\(focRC.rawValue) wasActive=\(wasActive) \(sl)")
    }

    @discardableResult
    func makeFrontAndKeyWithoutRaise() -> String? {
        if leftToModal("makeFrontAndKey") { return nil }
        guard var psn = processSerialNumber() else { return nil }
        let setFrontRC = _SLPSSetFrontProcessWithOptions(&psn, UInt32(windowID), kCPSUserGenerated)

        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xF8
        bytes[0x08] = 0x01
        bytes[0x3a] = 0x10
        var widBytes = UInt32(windowID)
        withUnsafeBytes(of: &widBytes) { src in
            for i in 0..<4 { bytes[0x3c + i] = src[i] }
        }
        for i in 0..<0x10 { bytes[0x20 + i] = 0xFF }
        let post1RC = SLPSPostEventRecordTo(&psn, &bytes[0])

        bytes[0x08] = 0x02
        let post2RC = SLPSPostEventRecordTo(&psn, &bytes[0])
        return "sl front=\(setFrontRC.rawValue) post1=\(post1RC.rawValue) post2=\(post2RC.rawValue)"
    }

    private func processSerialNumber() -> ProcessSerialNumber? {
        var psn = ProcessSerialNumber()
        guard GetProcessForPID(ownerPID, &psn) == noErr else {
            hyprLog(.notice, .focus, "makeFrontAndKey(\(windowID)) GetProcessForPID failed")
            return nil
        }
        return psn
    }

    static var lastSyntheticClick: (at: TimeInterval, windowID: CGWindowID, pid: pid_t)?

    func focusViaSyntheticClick() {
        if Self.modalHolder?(self) != nil { return }
        Self.activationObserver?(ownerPID)
        guard let frame = onScreenFrame() else {
            hyprLog(.notice, .focus, "focusViaSyntheticClick(\(windowID)) no frame")
            return
        }
        let target = CGPoint(x: frame.midX, y: frame.minY + 4)
        guard let down = CGEvent(mouseEventSource: nil,
                                 mouseType: .leftMouseDown,
                                 mouseCursorPosition: target,
                                 mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil,
                               mouseType: .leftMouseUp,
                               mouseCursorPosition: target,
                               mouseButton: .left) else {
            hyprLog(.notice, .focus, "focusViaSyntheticClick(\(windowID)) CGEvent create failed")
            return
        }
        down.postToPid(ownerPID)
        up.postToPid(ownerPID)
        Self.lastSyntheticClick = (ProcessInfo.processInfo.systemUptime, windowID, ownerPID)
        hyprLog(.debug, .focus, "focusViaSyntheticClick(\(windowID)) posted at (\(Int(target.x)),\(Int(target.y)))")
    }

    static func == (lhs: HyprWindow, rhs: HyprWindow) -> Bool {
        lhs.windowID == rhs.windowID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(windowID)
    }
}
