import SwiftUI

/// The header has a fixed footprint. Let the compositor advance both clocks without laying out the notch.
struct HeaderSprite: NSViewRepresentable, Equatable {
    let state: MochiState
    let seed: String
    let start: Date
    let repeats: Bool
    let primary: Bool
    var idleSince: Date?
    let reduceMotion: Bool
    var paused: Bool

    func makeNSView(context: Context) -> HeaderSpriteView { HeaderSpriteView() }

    func updateNSView(_ view: HeaderSpriteView, context: Context) {
        view.configure(self)
    }

    static func dismantleNSView(_ view: HeaderSpriteView, coordinator: ()) { view.stop() }

    /// What is drawn, apart from what only starts or stops its motion.
    var pose: HeaderSprite {
        var pose = self
        pose.idleSince = nil
        pose.paused = false
        return pose
    }

    func presentation(at date: Date) -> SpriteSheetPresentation {
        var mirroring = SpriteMirroring()
        mirroring.update(seed: seed, state: state)
        return mirroring.spriteSheetPresentation(state: state, seed: seed, at: date)
    }

    func nextTransition(after date: Date) -> Date? {
        guard !paused, !reduceMotion, case .timed(let range) = state.mirrorPolicy else { return nil }
        let turn = SpriteMirrorPolicy.timedWindow(state: state, seed: seed, date: date, range: range).end
        if state.bobAmplitude > 0, let settle = GrassSpriteMotion.idleSettleDate(state: state, idleSince: idleSince) {
            return settle > date ? min(turn, settle) : nil
        }
        return turn
    }

    func frameRect(_ index: Int) -> CGRect {
        let columns = state.columns
        let rows = (state.frameCount + columns - 1) / columns
        let width = 1 / CGFloat(columns), height = 1 / CGFloat(rows)
        return CGRect(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * height,
                      width: width, height: height)
    }

    func animateFrames(on layer: CALayer, at date: Date, time: CFTimeInterval) {
        let count = state.frameCount
        let fps = state.animationFPS
        let elapsed = date.timeIntervalSince(start)
        let frame = max(0, elapsed) * fps
        let index = repeats ? Int(frame) % count : min(Int(frame), count - 1)
        layer.contentsRect = frameRect(reduceMotion ? 0 : index)
        guard !reduceMotion, !paused, count > 1, repeats || index < count - 1 else { return }

        // Keep only the fractional loop in CA time. A one-shot holds its last frame after removal.
        let phase = repeats && elapsed > 0 ? frame.truncatingRemainder(dividingBy: Double(count)) / fps : elapsed
        if !repeats { layer.contentsRect = frameRect(count - 1) }
        let frames = CAKeyframeAnimation(keyPath: "contentsRect")
        frames.values = (0..<count).map { NSValue(rect: frameRect($0)) }
        frames.calculationMode = .discrete
        frames.duration = Double(count) / fps
        frames.beginTime = time - phase
        frames.fillMode = .backwards
        frames.repeatCount = repeats ? .infinity : 0
        layer.add(frames, forKey: "frames")
    }

    func animateMotion(on layer: CALayer, at date: Date, time: CFTimeInterval, scale: CGFloat) {
        let center = CGPoint(x: 16, y: 16)
        layer.position = center
        guard !reduceMotion else { return }
        let sob = state.emotion == .sob
        let amplitude = state.bobAmplitude * (primary ? 1 : 0.67)
        let settled = GrassSpriteMotion.isIdleSettled(state: state, idleSince: idleSince, now: date)
        guard sob || (amplitude > 0 && !settled) else { return }

        let duration = sob ? 0.5 : state.bobDuration
        let interval = state.motionFrameInterval
        let count = Int((duration / interval).rounded())
        let positions = (0..<count).map { index in
            let sample = date.addingTimeInterval(Double(index) * interval)
            let x = sob ? trembleOffset(at: sample, amplitude: 0.5) : 0
            let y = bobOffset(at: sample, duration: duration, amplitude: amplitude)
            return CGPoint(x: center.x + (x * scale).rounded() / scale,
                           y: center.y + (y * scale).rounded() / scale)
        }
        layer.position = positions[0]
        guard !paused, positions.contains(where: { $0 != positions[0] }) else { return }
        let motion = CAKeyframeAnimation(keyPath: "position")
        motion.values = positions.map { NSValue(point: $0) }
        motion.calculationMode = .discrete
        motion.duration = duration
        motion.beginTime = time
        motion.repeatCount = .infinity
        layer.add(motion, forKey: "motion")
    }
}

final class HeaderSpriteView: NSView {
    nonisolated deinit {}

    private let sprite = CALayer()
    private var configuration: HeaderSprite?
    private var drawnPose: HeaderSprite?
    private var transition: Task<Void, Never>?
    private var wake: MochiWakeObserver?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(notificationCenter: NotificationCenter = .default) {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        wantsLayer = true
        layer?.masksToBounds = false
        sprite.bounds = bounds
        sprite.minificationFilter = .nearest
        sprite.magnificationFilter = .nearest
        layer?.addSublayer(sprite)
        // VoiceOver found the SwiftUI image by its name; keep the mascot reachable the same way.
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        wake = MochiWakeObserver(center: notificationCenter) { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    func configure(_ value: HeaderSprite) {
        guard configuration != value else { return }
        configuration = value
        refresh()
    }

    func stop() {
        transition?.cancel()
        transition = nil
        sprite.removeAllAnimations()
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let configuration, let window else { return stop() }
        // Paused holds the pose on screen; a mascot that changed meanwhile still gets drawn, standing still.
        if configuration.paused, !configuration.reduceMotion, configuration.pose == drawnPose {
            if let held = sprite.presentation() {
                sprite.contentsRect = held.contentsRect
                sprite.position = held.position
            }
            return stop()
        }

        stop()
        drawnPose = configuration.pose
        let date = Date()
        let time = sprite.convertTime(CACurrentMediaTime(), from: nil)
        let presentation = configuration.presentation(at: date)
        let sheet = RobotSpriteSheet.image(presentation.spriteSheetName, driver: configuration.state.robotDriver)
            ?? NSImage(named: presentation.spriteSheetName)
        sprite.contents = sheet?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        setAccessibilityLabel(presentation.spriteSheetName)
        sprite.setAffineTransform(CGAffineTransform(scaleX: presentation.renderMirrored ? -1 : 1, y: 1))
        configuration.animateFrames(on: sprite, at: date, time: time)
        configuration.animateMotion(on: sprite, at: date, time: time, scale: window.backingScaleFactor)
        if let next = configuration.nextTransition(after: date) {
            transition = Task { [weak self] in
                if await GrassSpriteMotion.sleep(until: next) { self?.refresh() }
            }
        }
    }
}
