import Foundation

/// Decorative playback motion. Paused and Reduce Motion states always use the same baseline.
nonisolated enum WaveformLevels {
    static func height(index: Int, count: Int, time: Double, availableHeight: CGFloat, isPlaying: Bool, reduceMotion: Bool) -> CGFloat {
        let baseline = min(2, max(0, availableHeight))
        guard isPlaying, !reduceMotion else { return baseline }
        let position = count > 1 ? Double(index) / Double(count - 1) : 0.5
        let envelope = 0.45 + 0.55 * sin(position * .pi)
        let seed = Double(index) * 1.618
        let wobble = 0.5 + 0.5 * sin(time * (5.1 + seed.truncatingRemainder(dividingBy: 2.3)) + seed * 3.1)
        let shimmer = 0.5 + 0.5 * sin(time * (8.7 + seed.truncatingRemainder(dividingBy: 3.7)) + seed)
        let beat = pow(0.5 + 0.5 * sin(time * 2 * .pi * 2), 4)
        let level = min(1, max(0.08, envelope * (0.1 + 0.55 * wobble * wobble + 0.2 * shimmer + 0.3 * beat)))
        return max(baseline, availableHeight * CGFloat(level))
    }

    /// The height for real music `levels` (0...1, bass first), spread over however many bars there are.
    static func height(index: Int, count: Int, levels: [Double], availableHeight: CGFloat) -> CGFloat {
        let baseline = min(2, max(0, availableHeight))
        guard let last = levels.indices.last else { return baseline }
        let position = count > 1 ? Double(index) / Double(count - 1) * Double(last) : Double(last) / 2
        let lower = min(last, max(0, Int(position))), upper = min(last, lower + 1)
        let level = levels[lower] + (levels[upper] - levels[lower]) * (position - Double(lower))
        return max(baseline, availableHeight * CGFloat(min(1, max(0, level))))
    }
}
