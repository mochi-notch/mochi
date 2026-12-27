import AppKit
import SwiftUI

/// Draws the waveform with plain layers. A SwiftUI timeline would lay out the whole notch window
/// again for every frame, on the same thread that opens Settings and answers clicks.
struct WaveformBars: NSViewRepresentable {
    var barCount: Int
    var palette: WaveformPalette
    /// False draws the flat baseline.
    var isActive: Bool
    /// Holds the current frame while nobody can see it.
    var isPaused: Bool
    var followsAudio: Bool

    func makeNSView(context: Context) -> WaveformBarsView { WaveformBarsView() }

    func updateNSView(_ view: WaveformBarsView, context: Context) { view.configuration = self }

    static func dismantleNSView(_ view: WaveformBarsView, coordinator: ()) { view.stop() }
}

final class WaveformBarsView: NSView {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}

    var configuration: WaveformBars? {
        didSet { configurationChanged(from: oldValue) }
    }
    /// Where live levels come from. Nil levels mean the made-up motion.
    var liveLevels: @MainActor () -> [Double]? = { MusicLevelService.shared.levels }

    private(set) var barHeights: [CGFloat] = []
    private var bars: [CALayer] = []
    private var displayLink: CADisplayLink?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Clicks belong to the SwiftUI view around the bars.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        barHeights = []
        draw(at: CACurrentMediaTime())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDisplayLink()
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func configurationChanged(from old: WaveformBars?) {
        guard let configuration else { return }
        if old?.barCount != configuration.barCount || old?.palette != configuration.palette {
            let count = max(1, configuration.barCount)
            if bars.count != count {
                bars.forEach { $0.removeFromSuperlayer() }
                bars = (0..<count).map { _ in CALayer() }
                bars.forEach { layer?.addSublayer($0) }
                barHeights = []
            }
            withoutAnimation {
                for (index, bar) in bars.enumerated() {
                    let fraction = count > 1 ? Double(index) / Double(count - 1) : 0
                    bar.backgroundColor = NSColor(configuration.palette.color(at: fraction)).cgColor
                }
            }
        }
        updateDisplayLink()
        if !configuration.isPaused || !configuration.isActive { draw(at: CACurrentMediaTime()) }
    }

    private func updateDisplayLink() {
        guard let configuration, configuration.isActive, !configuration.isPaused, window != nil else { return stop() }
        if displayLink == nil {
            displayLink = displayLink(target: self, selector: #selector(tick))
            displayLink?.add(to: .main, forMode: .common)
        }
        let rate: Float = configuration.followsAudio ? 30 : 20
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    }

    @objc private func tick(_ link: CADisplayLink) { draw(at: link.timestamp) }

    func draw(at time: Double) {
        guard let configuration, !bars.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let count = bars.count, available = bounds.height
        let levels = configuration.isActive && configuration.followsAudio ? liveLevels() : nil
        let heights = (0..<count).map { index in
            let height = if let levels {
                WaveformLevels.height(index: index, count: count, levels: levels, availableHeight: available)
            } else {
                WaveformLevels.height(
                    index: index, count: count, time: time, availableHeight: available,
                    isPlaying: configuration.isActive, reduceMotion: false
                )
            }
            // Half points are whole pixels on a notched Mac's display, so smaller changes would not show.
            return (height * 2).rounded() / 2
        }
        guard heights != barHeights else { return }
        barHeights = heights
        let width = bounds.width / (CGFloat(count) * 2 - 1)
        withoutAnimation {
            for (index, bar) in bars.enumerated() {
                bar.frame = CGRect(x: CGFloat(index) * width * 2, y: (available - heights[index]) / 2, width: width, height: heights[index])
                bar.cornerRadius = min(width, heights[index]) / 2
            }
        }
    }

    private func withoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }
}
