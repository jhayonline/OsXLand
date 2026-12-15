import AppKit
import ScreenCaptureKit

struct WorkspaceSlidePlan: Equatable {
    let screen: NSScreen
    let forward: Bool
    let duration: TimeInterval

    static func forward(from current: Int, to target: Int, hint: Bool?) -> Bool {
        hint ?? (target > current)
    }

    static func region(of screen: NSScreen) -> CGRect {
        screen.visibleFrame
    }

    static func sourceRect(for region: CGRect, on screenFrame: CGRect) -> CGRect {
        CGRect(x: region.minX - screenFrame.minX, y: screenFrame.maxY - region.maxY,
               width: region.width, height: region.height)
    }
}

final class WorkspaceSlide {
    static let captureTimeout: TimeInterval = 0.25
    static let settleBeforeSecondCapture: TimeInterval = 0.03
    static let timing = CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.25, 1)

    private var panel: NSPanel?
    private var busy = false
    private var generation = 0
    private var waiting: (plan: () -> WorkspaceSlidePlan?, perform: () -> Void)?

    var isAvailable: Bool {
        guard #available(macOS 14.0, *) else { return false }
        return CGPreflightScreenCaptureAccess()
    }

    func run(plan makePlan: @escaping () -> WorkspaceSlidePlan?, perform: @escaping () -> Void) {
        mainThreadOnly()
        if busy {
            if waiting != nil { hyprLog(.debug, .overlay, "slide: a queued switch was replaced") }
            waiting = (makePlan, perform)
            return
        }
        guard let plan = makePlan(), isAvailable, #available(macOS 14.0, *) else {
            perform()
            return
        }
        busy = true
        generation &+= 1
        let token = generation
        let started = CACurrentMediaTime()
        let region = WorkspaceSlidePlan.region(of: plan.screen)
        var switched = false
        func switchOnce() {
            guard !switched else { return }
            switched = true
            perform()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureTimeout) { [weak self] in
            guard let self, self.generation == token, !switched else { return }
            hyprLog(.notice, .overlay, "slide: first capture took over \(Int(Self.captureTimeout * 1000))ms — switching without it")
            switchOnce()
            self.finish(token)
        }
        Self.capture(region, on: plan.screen) { [weak self] before in
            guard let self, self.generation == token, !switched else { return }
            guard let before else {
                hyprLog(.notice, .overlay, "slide: first capture failed — switching without it")
                switchOnce()
                self.finish(token)
                return
            }
            let captured = Int((CACurrentMediaTime() - started) * 1000)
            let cover = self.showCover(before, in: region)
            CATransaction.flush()
            switchOnce()
            let switchedAt = CACurrentMediaTime()
            var moving = false
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleBeforeSecondCapture + Self.captureTimeout) { [weak self] in
                guard let self, self.generation == token, !moving else { return }
                moving = true
                hyprLog(.notice, .overlay, "slide: second capture took over \(Int(Self.captureTimeout * 1000))ms — fading")
                self.animate(cover, to: nil, forward: plan.forward, duration: plan.duration) { [weak self] in
                    self?.finish(token)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleBeforeSecondCapture) { [weak self] in
                guard self != nil else { return }
                Self.capture(region, on: plan.screen) { [weak self] after in
                    guard let self, self.generation == token, !moving else { return }
                    moving = true
                    let total = Int((CACurrentMediaTime() - started) * 1000)
                    hyprLog(.debug, .overlay, "slide: first capture \(captured)ms, switch \(Int((switchedAt - started) * 1000) - captured)ms, "
                            + "moving at +\(total)ms for \(Int(plan.duration * 1000))ms" + (after == nil ? ", second capture failed: fading" : ""))
                    self.animate(cover, to: after, forward: plan.forward, duration: plan.duration) { [weak self] in
                        self?.finish(token)
                    }
                }
            }
        }
    }

    private func finish(_ token: Int) {
        guard generation == token else { return }
        panel?.orderOut(nil)
        panel?.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        busy = false
        if let next = waiting {
            waiting = nil
            run(plan: next.plan, perform: next.perform)
        }
    }

    private struct Cover {
        let strip: CALayer
        let width: CGFloat
    }

    private func showCover(_ image: CGImage, in region: CGRect) -> Cover {
        let p = panel ?? makePanel()
        panel = p
        p.setFrame(region, display: false)
        let host = p.contentView!
        host.frame = CGRect(origin: .zero, size: region.size)
        let root = host.layer!
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        root.masksToBounds = true
        let strip = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.frame = root.bounds
        let old = CALayer()
        old.frame = root.bounds
        old.contents = image
        old.contentsGravity = .resize
        strip.addSublayer(old)
        root.addSublayer(strip)
        CATransaction.commit()
        p.orderFrontRegardless()
        return Cover(strip: strip, width: region.width)
    }

    private func animate(_ cover: Cover, to image: CGImage?, forward: Bool, duration: TimeInterval,
                         completion: @escaping () -> Void) {
        let strip = cover.strip
        let shift = forward ? -cover.width : cover.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let image {
            let new = CALayer()
            new.frame = strip.bounds.offsetBy(dx: -shift, dy: 0)
            new.contents = image
            new.contentsGravity = .resize
            strip.addSublayer(new)
        }
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        if image != nil {
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = strip.position.x
            move.toValue = strip.position.x + shift
            move.duration = duration
            move.timingFunction = Self.timing
            move.fillMode = .forwards
            move.isRemovedOnCompletion = false
            strip.add(move, forKey: "slide")
        } else {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = duration
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            strip.add(fade, forKey: "slide")
        }
        CATransaction.commit()
    }

    private func makePanel() -> NSPanel {
        let p = ClickThroughPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary]
        p.animationBehavior = .none
        let host = NSView()
        host.wantsLayer = true
        p.contentView = host
        return p
    }

    private static var shareable: (content: SCShareableContent, at: CFTimeInterval)?

    @available(macOS 14.0, *)
    private static func capture(_ region: CGRect, on screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        let done: (CGImage?) -> Void = { image in DispatchQueue.main.async { completion(image) } }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { done(nil); return }
        let scale = screen.backingScaleFactor
        let source = WorkspaceSlidePlan.sourceRect(for: region, on: screen.frame)
        func shoot(_ content: SCShareableContent) {
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                DispatchQueue.main.async { shareable = nil }
                done(nil)
                return
            }
            let mine = content.applications.filter { $0.processID == getpid() }
            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = source
            config.width = Int(source.width * scale)
            config.height = Int(source.height * scale)
            config.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let error { hyprLog(.debug, .overlay, "slide: capture error \(error.localizedDescription)") }
                done(image)
            }
        }
        DispatchQueue.main.async {
            if let cached = shareable, CACurrentMediaTime() - cached.at < 30 {
                shoot(cached.content)
                return
            }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                guard let content else { done(nil); return }
                DispatchQueue.main.async { shareable = (content, CACurrentMediaTime()) }
                shoot(content)
            }
        }
    }
}
