import AppKit
import AVFoundation

final class StageView: NSView {
    private let player: Player
    private let chrome: Chrome
    private let before = CALayer()
    private let after = CALayer()
    private let shadeBefore = CAGradientLayer()
    private let shadeAfter = CAGradientLayer()
    private let picture = CALayer()
    private let words = CALayer()
    private var screen: AVSampleBufferDisplayLayer?
    private var link: CADisplayLink?
    private let subtitleQueue = DispatchQueue(label: "kino.subtitles", qos: .userInteractive)
    private var isRendering = false
    private var shownAmbient: CGImage?

    override var isFlipped: Bool { true }

    init(player: Player, chrome: Chrome) {
        self.player = player
        self.chrome = chrome
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        for (bar, shade) in [(before, shadeBefore), (after, shadeAfter)] {
            bar.contentsGravity = .resize
            bar.magnificationFilter = .linear
            bar.masksToBounds = true
            shade.colors = [0.0, 0.34, 0.6].map { CGColor(gray: 0, alpha: $0) }
            layer?.addSublayer(bar)
            layer?.addSublayer(shade)
        }
        picture.masksToBounds = false
        layer?.addSublayer(picture)
        layer?.addSublayer(words)
        player.onEngineChange = { [weak self] in self?.attach() }
        player.onLayoutChange = { [weak self] in self?.arrange(animated: true) }
        watchAmbient()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    override func layout() {
        super.layout()
        arrange(animated: false)
    }

    private func attach() {
        let old = screen
        screen = nil
        if let engine = player.engine, player.info.hasVideo {
            picture.addSublayer(engine.layer)
            screen = engine.layer
        }
        old?.removeFromSuperlayer()
        words.sublayers = nil
        arrange(animated: false)
    }

    private var plan: StageLayout {
        StageLayout(stage: bounds.size, video: player.info.videoSize ?? .zero, fills: player.fills)
    }

    private func arrange(animated: Bool) {
        let plan = plan
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.28)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1))
        picture.frame = plan.picture
        words.frame = plan.picture
        if let screen {
            let turned = player.info.rotation % 180 != 0
            let size = plan.picture.size
            screen.bounds = CGRect(origin: .zero, size: turned ? CGSize(width: size.height, height: size.width) : size)
            screen.position = CGPoint(x: size.width / 2, y: size.height / 2)
            screen.setAffineTransform(CGAffineTransform(rotationAngle: Double(player.info.rotation) * .pi / 180))
        }
        let visible = screen != nil
        for (bar, shade, frame, isBefore) in [(before, shadeBefore, plan.before, true), (after, shadeAfter, plan.after, false)] {
            bar.isHidden = !visible
            shade.isHidden = !visible
            bar.transform = CATransform3DIdentity
            bar.frame = frame
            bar.transform = plan.barsAreHorizontal ? CATransform3DMakeScale(1, -1, 1) : CATransform3DMakeScale(-1, 1, 1)
            let reach = plan.barsAreHorizontal
                ? min(1, frame.height / max(1, plan.picture.height)) : min(1, frame.width / max(1, plan.picture.width))
            let near = max(0.12, reach)
            bar.contentsRect = plan.barsAreHorizontal
                ? CGRect(x: 0, y: isBefore ? 0 : 1 - near, width: 1, height: near)
                : CGRect(x: isBefore ? 0 : 1 - near, y: 0, width: near, height: 1)
            shade.frame = frame
            let inner = isBefore ? 1.0 : 0.0
            shade.startPoint = plan.barsAreHorizontal ? CGPoint(x: 0.5, y: inner) : CGPoint(x: inner, y: 0.5)
            shade.endPoint = plan.barsAreHorizontal ? CGPoint(x: 0.5, y: 1 - inner) : CGPoint(x: 1 - inner, y: 0.5)
        }
        CATransaction.commit()
    }

    private func watchAmbient() {
        withObservationTracking { _ = player.ambient?.image } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.glow(); self?.watchAmbient() } }
        }
    }

    private func glow() {
        guard let image = player.ambient?.image, image !== shownAmbient else { return }
        let first = shownAmbient == nil
        shownAmbient = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in [before, after] {
            if !first {
                let fade = CABasicAnimation(keyPath: "contents")
                fade.fromValue = bar.presentation()?.contents ?? bar.contents
                fade.toValue = image
                fade.duration = 0.45
                bar.add(fade, forKey: "glow")
            }
            bar.contents = image
        }
        CATransaction.commit()
    }

    @objc private func tick() {
        guard !isRendering, let engine = player.engine, player.info.hasVideo, window?.occlusionState.contains(.visible) == true else { return }
        let picture = plan.picture, scale = window?.backingScaleFactor ?? 2
        let below = min(max(0, bounds.height - picture.maxY), 64)
        let canvas = SubtitleRenderer.Canvas(video: picture.size, below: below, scale: scale, lift: lift(above: bounds.height - picture.maxY - below))
        let time = engine.time
        isRendering = true
        subtitleQueue.async { [weak self, subtitles = engine.subtitles] in
            let output = subtitles.render(at: time, on: canvas)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isRendering = false
                    if case .changed(let pieces) = output, engine === self.player.engine { self.draw(pieces, scale: scale) }
                }
            }
        }
    }

    private func lift(above room: CGFloat) -> CGFloat {
        chrome.isVisible ? max(0, ControlSize(bounds.size).height - room) : 0
    }

    private func draw(_ pieces: [SubtitleRenderer.Piece], scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        words.sublayers = pieces.isEmpty ? nil : pieces.map { piece in
            let layer = CALayer()
            layer.contents = piece.image
            layer.contentsScale = scale
            layer.frame = piece.frame
            return layer
        }
        CATransaction.commit()
    }
}
