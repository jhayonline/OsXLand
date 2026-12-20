import SwiftUI
import UniformTypeIdentifiers

final class PlayerWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

final class OverlayView: NSHostingView<RootView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

final class ContentView: NSView {
    var onMove: (() -> Void)?
    var onExit: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove?() }
    override func mouseEntered(with event: NSEvent) { onMove?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}

@MainActor
final class PlayerWindowController: NSWindowController, NSWindowDelegate {
    let player = Player()
    static let fadedButtonAlpha = 0.02

    private let chrome = Chrome()
    private var hideTask: Task<Void, Never>?
    private var scrolled: CGFloat = 0
    private var wasFilled = false
    var onClose: ((PlayerWindowController) -> Void)?

    init() {
        let window = PlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Kino"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 200, height: 120)
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.center()

        let content = ContentView()
        let stage = StageView(player: player, chrome: chrome)
        let overlay = OverlayView(rootView: RootView(
            player: player, chrome: chrome,
            openFiles: { [weak self] in self?.openFiles() },
            chooseSubtitles: { [weak self] in self?.chooseSubtitles() },
            toggleFullScreen: { [weak self] in self?.toggleFullScreen() }))
        overlay.sizingOptions = []
        for view in [stage, overlay] {
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        content.onMove = { [weak self] in self?.wake() }
        content.onExit = { [weak self] in self?.hide(after: 0.25) }
        content.onScroll = { [weak self] in self?.scroll($0) }
        window.contentView = content
        window.initialFirstResponder = content
        window.onKey = { [weak self] in self?.key($0) ?? false }
        watch()
    }

    required init?(coder: NSCoder) { nil }

    func open(_ urls: [URL]) {
        player.open(urls)
        wake()
    }

    func openFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose videos, songs or a folder of them."
        if panel.runModal() == .OK { open(PlayQueue.sorted(panel.urls)) }
    }

    func chooseSubtitles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaName.subtitleEndings.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = player.url?.deletingLastPathComponent()
        if panel.runModal() == .OK, let file = panel.url { player.loadSubtitles(file) }
    }

    func windowWillClose(_ notification: Notification) {
        hideTask?.cancel()
        player.close()
        onClose?(self)
    }

    func windowDidEnterFullScreen(_ notification: Notification) { wake() }
    func windowDidExitFullScreen(_ notification: Notification) { wake() }

    private var nextFullScreenStep: FullScreenStep {
        guard let window, let screen = window.screen else { return .native }
        return FullScreenStep(isNative: window.styleMask.contains(.fullScreen), isTiling: OsXLandLink.tool != nil,
                              fillsScreen: FullScreenStep.fills(window.frame, screen.visibleFrame), wasFilled: wasFilled)
    }

    private func toggleFullScreen() {
        let step = nextFullScreenStep
        guard step != .native, let tool = OsXLandLink.tool else {
            window?.toggleFullScreen(nil)
            return
        }
        Task {
            if await OsXLandLink.dispatch("fullscreen", with: tool) { wasFilled = step == .fillTile }
            else if step == .fillTile { window?.toggleFullScreen(nil) }
        }
    }

    private func watch() {
        withObservationTracking {
            let name = player.phase == .idle ? "Kino" : player.title
            window?.title = name
            window?.representedURL = player.phase == .idle ? nil : player.url
            window?.standardWindowButton(.documentIconButton)?.isHidden = true
            _ = player.isPlaying
            _ = player.showsQueue
            _ = player.showsSound
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.watch(); self?.wake() }
            }
        }
    }

    private func wake() {
        hideTask?.cancel()
        setChrome(visible: true)
        NSCursor.setHiddenUntilMouseMoves(false)
        hide(after: 2.2)
    }

    private func hide(after delay: Double) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.canHide else { return }
            self.setChrome(visible: false)
            if self.isPointerInside, self.window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private var isPointerInside: Bool { window.map { $0.frame.contains(NSEvent.mouseLocation) } ?? false }

    private var canHide: Bool {
        guard player.phase == .ready, player.info.hasVideo, !player.showsQueue, !player.showsSound, NSEvent.pressedMouseButtons == 0 else { return false }
        return player.isPlaying || !isPointerInside
    }

    private func setChrome(visible: Bool) {
        chrome.isVisible = visible
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.animator().alphaValue = visible ? 1 : Self.fadedButtonAlpha
        }
    }

    private func scroll(_ event: NSEvent) {
        guard player.phase == .ready, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        scrolled += event.scrollingDeltaY * direction * (event.hasPreciseScrollingDeltas ? 1 : 8)
        guard abs(scrolled) >= 8 else { return }
        player.changeVolume(by: Float(scrolled / 8) * 0.01)
        scrolled = 0
    }

    private func key(_ event: NSEvent) -> Bool {
        if player.showsQueue, event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "a" {
            player.selectAll()
            return true
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch event.specialKey {
        case .leftArrow: player.skip(shift ? -30 : -5)
        case .rightArrow: player.skip(shift ? 30 : 5)
        case .upArrow: player.changeVolume(by: 0.05)
        case .downArrow: player.changeVolume(by: -0.05)
        case .delete, .deleteForward, .backspace:
            guard player.showsQueue else { return false }
            player.removeSelection()
        case .home: player.seek(to: 0)
        case .pageUp: player.skipChapter(-1)
        case .pageDown: player.skipChapter(1)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ", "k": player.togglePlay()
            case "j": player.skip(-10)
            case "l": player.skip(10)
            case "m": player.toggleMute()
            case "f": toggleFullScreen()
            case "z": player.toggleFill()
            case "s": player.cycleSubtitles()
            case "a": player.cycleAudio()
            case "n": player.next()
            case "p": player.previous()
            case "e": player.showsSound.toggle()
            case "q": player.showsQueue.toggle()
            case "r": player.cyclePlayMode()
            case "x": player.toggleShuffle()
            case ",": player.step(-1)
            case ".": player.step(1)
            case "[": player.changeRate(-1)
            case "]": player.changeRate(1)
            case "\u{1b}":
                if player.isSelecting { player.stopSelecting() }
                else if player.showsQueue { player.showsQueue = false }
                else if player.showsSound { player.showsSound = false }
                else if window?.styleMask.contains(.fullScreen) == true || nextFullScreenStep == .restoreTile { toggleFullScreen() }
                else { return false }
            default: return false
            }
        }
        return true
    }
}
