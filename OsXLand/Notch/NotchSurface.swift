import AppKit
import SwiftUI

final class NotchPanel: NSPanel {
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = Self.level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

protocol NotchDropHandler: AnyObject {
    func dragOver(_ info: NSDraggingInfo) -> NSDragOperation
    func dragOut()
    func canTakeDrop() -> Bool
    func takeDrop(_ info: NSDraggingInfo) -> Bool
}

private final class NotchHostingView: NSHostingView<NotchView> {
    var onPointerMove: () -> Void = {}
    weak var dropHandler: NotchDropHandler?
    private var tracking: NSTrackingArea?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragOver(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragOver(sender) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHandler?.dragOut()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.canTakeDrop() ?? false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.takeDrop(sender) ?? false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerMove()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerMove()
    }
}

final class NotchDropCatcherView: NSView {
    var onPointerMove: () -> Void = {}
    weak var dropHandler: NotchDropHandler?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerMove() }
    override func mouseMoved(with event: NSEvent) { onPointerMove() }
    override func mouseExited(with event: NSEvent) { onPointerMove() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragOver(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragOver(sender) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHandler?.dragOut()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.canTakeDrop() ?? false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.takeDrop(sender) ?? false
    }
}

final class NotchSurface: NotchDropHandler {
    let displayID: CGDirectDisplayID
    private let panel: NotchPanel
    private let model: NotchViewModel
    private var interaction = NotchInteraction()
    private var timers: [NotchInteraction.Timer: DispatchWorkItem] = [:]
    private var pointerInside = false

    private let airDropEnabled: () -> Bool
    private let catcher: NotchPanel
    private var dropWatch: Timer?
    private var releasedAt: Date?

    static let dropWatchInterval: TimeInterval = 1.0 / 30
    static let dropReleaseGrace: TimeInterval = 0.5

    init(displayID: CGDirectDisplayID, geometry: NotchGeometry, airDropEnabled: @escaping () -> Bool,
         onMediaCommand: @escaping (MediaCommand) -> Void) {
        self.displayID = displayID
        self.airDropEnabled = airDropEnabled
        let layout = NotchLayout(geometry: geometry)
        model = NotchViewModel(layout: layout)
        panel = NotchPanel(frame: layout.panelFrame())
        catcher = NotchPanel(frame: Self.catcherFrame(layout))
        catcher.ignoresMouseEvents = false
        model.onMediaCommand = onMediaCommand
        model.onCaptureAction = { [weak self] action, capture in
            self?.handleCapture(action, on: capture)
        }
        let host = NotchHostingView(rootView: NotchView(model: model))
        panel.contentView = host
        host.onPointerMove = { [weak self] in self?.pointerMoved(to: NSEvent.mouseLocation) }
        host.dropHandler = self
        host.registerForDraggedTypes([.fileURL])
        let catchView = NotchDropCatcherView()
        catchView.wantsLayer = true
        catchView.dropHandler = self
        catchView.onPointerMove = { [weak self] in self?.pointerMoved(to: NSEvent.mouseLocation) }
        catchView.registerForDraggedTypes([.fileURL])
        catcher.contentView = catchView
        catcher.backgroundColor = Self.catcherColor(geometry.kind)
    }

    static func catcherFrame(_ layout: NotchLayout) -> CGRect {
        layout.geometry.kind == .hardware ? layout.geometry.rest : layout.hitFrame(.rest)
    }

    static func catcherColor(_ kind: NotchGeometry.Kind) -> NSColor {
        kind == .hardware ? .black : NSColor.black.withAlphaComponent(0.01)
    }

    var geometry: NotchGeometry { model.layout.geometry }
    var isExpanded: Bool { interaction.phase == .expanded }
    var opensOnHover: Bool {
        get { opensOnHoverSetting }
        set {
            opensOnHoverSetting = newValue
            interaction.opensOnHover = newValue && canOpen
        }
    }

    static let captureStackLimit = 3

    func showCapture(_ capture: NotchCapture) {
        model.showsAirDrop = airDropEnabled()
        model.captures.insert(capture, at: 0)
        if model.captures.count > Self.captureStackLimit {
            model.captures.removeLast(model.captures.count - Self.captureStackLimit)
        }
        model.flash += 1
        apply(interaction.handle(.captureArrived))
        refreshPresentation()
        pointerMoved(to: NSEvent.mouseLocation)
    }

    private func handleCapture(_ action: NotchCaptureAction, on capture: NotchCapture) {
        NotchCaptureAction.perform(action, on: capture)
        switch action {
        case .copy:
            break
        case .airDrop:
            NotchAirDrop.shared.send([capture.url])
            dismissCapture()
        case .delete:
            model.captures.removeAll { $0.id == capture.id }
            if model.captures.isEmpty { dismissCapture() }
        case .open, .reveal, .close:
            dismissCapture()
        }
    }

    private func dismissCapture() {
        apply(interaction.handle(.captureDismissed))
        refreshPresentation()
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        stopDropWatch()
        OwnPanelTracker.shared.untrack(panel)
        panel.orderOut(nil)
        panel.close()
        catcher.orderOut(nil)
        catcher.close()
    }

    func update(geometry: NotchGeometry) {
        guard geometry != model.layout.geometry else { return }
        model.layout = NotchLayout(geometry: geometry)
        panel.setFrame(model.layout.panelFrame(), display: true)
        catcher.setFrame(Self.catcherFrame(model.layout), display: true)
        catcher.backgroundColor = Self.catcherColor(geometry.kind)
    }

    var onOpened: () -> Void = {}
    var canOpen = true {
        didSet { interaction.opensOnHover = opensOnHoverSetting && canOpen }
    }
    private var opensOnHoverSetting = true

    func update(panels media: Bool, calendar: Bool) {
        if model.showsMedia != media { model.showsMedia = media }
        if model.showsCalendar != calendar { model.showsCalendar = calendar }
        canOpen = media || calendar
    }

    func toggleOpen() {
        guard canOpen, model.content != nil else { return }
        apply(interaction.handle(.toggled))
        refreshPresentation()
    }

    static let notificationLifetime: TimeInterval = 6

    static func openApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func showNotification(_ note: AppNotification) -> Bool {
        let effects = interaction.handle(.noticeShown(Self.notificationLifetime))
        guard interaction.phase == .noticing else { return false }
        model.notice = nil
        model.notification = note
        apply(effects)
        refreshPresentation()
        return true
    }

    func showNotice(_ notice: NotchNotice) -> Bool {
        let effects = interaction.handle(.noticeShown(notice.lifetime))
        guard interaction.phase == .noticing else { return false }
        model.notification = nil
        model.notice = notice
        apply(effects)
        refreshPresentation()
        return true
    }

    func showHUD(_ hud: NotchHUD) {
        model.hud = hud
        apply(interaction.handle(.hudShown(hud.duration)))
        refreshPresentation()
    }

    func update(agenda: NotchAgenda) {
        if model.agenda != agenda { model.agenda = agenda }
    }

    func update(media: NowPlaying?, artwork: NSImage?) {
        if model.media != media { model.media = media }
        if model.artwork !== artwork { model.artwork = artwork }
    }

    func update(content: NotchContent?) {
        let previous = model.content
        model.content = content
        if content == nil, previous != nil {
            apply(interaction.handle(.contentCleared))
        } else if let content, let previous, content.workspace != previous.workspace {
            apply(interaction.handle(.workspaceChanged))
        }
        refreshPresentation()
    }

    func pointerMoved(to point: CGPoint) {
        let inside = isLive && model.layout.hitFrame(model.presentation).contains(point)
        guard inside != pointerInside else { return }
        pointerInside = inside
        hyprLog(.debug, .notch, "pointer \(inside ? "entered" : "left") notch on display \(displayID)")
        panel.ignoresMouseEvents = !inside
        apply(interaction.handle(inside ? .pointerEntered : .pointerExited))
        refreshPresentation()
    }

    func mouseDown(at point: CGPoint) {
        guard isLive else { return }
        let inside = model.layout.hitFrame(model.presentation).contains(point)
        if inside, model.presentation == .notice, let note = model.notification {
            NotchSurface.openApp(note.bundleID)
        }
        if inside && !canOpen && model.presentation != .notice { return }
        apply(interaction.handle(inside ? .clicked : .clickedOutside))
        refreshPresentation()
    }

    private var isLive: Bool {
        model.content != nil || [.capture, .drop, .hud, .notice].contains(model.presentation)
    }

    func dragOver(_ info: NSDraggingInfo) -> NSDragOperation {
        guard airDropEnabled(), info.draggingSource == nil else { return [] }
        let urls = NotchAirDrop.fileURLs(on: info.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        if interaction.phase != .dropping {
            beginFileDrop(count: urls.count)
        }
        if !model.dropTargeted { model.dropTargeted = true }
        return .copy
    }

    func dragOut() {
        if model.dropTargeted { model.dropTargeted = false }
    }

    func canTakeDrop() -> Bool {
        interaction.phase == .dropping
    }

    func takeDrop(_ info: NSDraggingInfo) -> Bool {
        let urls = NotchAirDrop.fileURLs(on: info.draggingPasteboard)
        guard interaction.phase == .dropping, !urls.isEmpty else { return false }
        hyprLog(.notice, .notch, "\(urls.count) file(s) dropped on the notch on display \(displayID)")
        let sent = NotchAirDrop.shared.send(urls)
        endFileDrop(reason: "dropped")
        return sent
    }

    private func beginFileDrop(count: Int) {
        hyprLog(.notice, .notch, "file drag of \(count) reached the notch on display \(displayID)")
        model.dropCount = count
        apply(interaction.handle(.fileDragEntered))
        panel.ignoresMouseEvents = false
        pointerInside = true
        refreshPresentation()
        releasedAt = nil
        dropWatch?.invalidate()
        let timer = Timer(timeInterval: Self.dropWatchInterval, repeats: true) { [weak self] _ in
            self?.watchFileDrop()
        }
        RunLoop.main.add(timer, forMode: .common)
        dropWatch = timer
    }

    private func watchFileDrop() {
        guard interaction.phase == .dropping else {
            stopDropWatch()
            return
        }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            let released = releasedAt ?? Date()
            releasedAt = released
            if Date().timeIntervalSince(released) > Self.dropReleaseGrace {
                endFileDrop(reason: "drag ended elsewhere")
            }
            return
        }
        let zone = model.layout.hitFrame(.drop).union(catcher.frame)
        if !zone.contains(NSEvent.mouseLocation) {
            endFileDrop(reason: "drag left the notch")
        }
    }

    private func stopDropWatch() {
        dropWatch?.invalidate()
        dropWatch = nil
        releasedAt = nil
    }

    private func endFileDrop(reason: String) {
        stopDropWatch()
        guard interaction.phase == .dropping else { return }
        hyprLog(.notice, .notch, "notch drop target closed: \(reason)")
        model.dropTargeted = false
        apply(interaction.handle(.fileDragLeft))
        pointerInside = false
        refreshPresentation()
        pointerMoved(to: NSEvent.mouseLocation)
    }

    private func apply(_ effects: [NotchInteraction.Effect]) {
        for effect in effects {
            switch effect {
            case .cancel(let timer):
                timers.removeValue(forKey: timer)?.cancel()
                if timer == .captureEnd { model.captureCountdown = nil }
            case .start(let timer, let delay):
                timers.removeValue(forKey: timer)?.cancel()
                if timer == .captureEnd {
                    model.captureCountdown = NotchViewModel.Countdown(start: Date(), duration: delay)
                }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.timers.removeValue(forKey: timer)
                    self.apply(self.interaction.handle(.timerFired(timer)))
                    self.refreshPresentation()
                }
                timers[timer] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private func refreshPresentation() {
        let next = interaction.presentation(hasContent: model.content != nil)
        if model.presentation != next {
            let opened = next == .expanded
            model.presentation = next
            if opened { onOpened() }
        }
        if next != .capture, next != .drop, !model.captures.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.model.presentation != .capture, self.model.presentation != .drop else { return }
                self.model.captures.removeAll()
                self.model.captureCountdown = nil
            }
        }
        if [.expanded, .capture, .drop, .notice].contains(next) {
            OwnPanelTracker.shared.track(panel)
        } else {
            OwnPanelTracker.shared.untrack(panel)
        }
        if geometry.kind == .pill, model.content == nil, ![.capture, .drop, .hud, .notice].contains(next) {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        let catches = airDropEnabled() && (geometry.kind == .hardware || model.content != nil)
        if catches, panel.isVisible {
            if !catcher.isVisible { catcher.order(.below, relativeTo: panel.windowNumber) }
        } else if catcher.isVisible, next != .drop {
            catcher.orderOut(nil)
        }
    }
}
