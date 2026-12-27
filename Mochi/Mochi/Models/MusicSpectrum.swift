import Accelerate
import Foundation

/// Turns a short stretch of sound into one level per band, bass first, for the waveform.
nonisolated struct MusicSpectrum {
    static let sampleCount = 2048
    /// Kick and bass, low mids, vocals, presence, cymbals.
    static let bandEdges: [Double] = [35, 130, 400, 1200, 3600, 11000]
    static var bandCount: Int { bandEdges.count - 1 }

    /// How many decibels below a band's recent peak its bar reaches the bottom.
    private static let range = 20.0
    /// Above 1, only real hits reach the top, so loud, busy songs still bounce.
    private static let contrast = 1.9
    /// Each band's peak sinks this fast, so quiet songs still fill the bars after a loud one.
    private static let peakFall = 2.5
    /// A band this far below the loudest one stays low instead of magnifying its noise.
    private static let bandFloor = 32.0
    private static let quietest = -75.0

    private let transform: vDSP.DiscreteFourierTransform<Float>
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: sampleCount, isHalfWindow: false)
    private let zeros = [Float](repeating: 0, count: sampleCount)
    private var peaks = [Double](repeating: quietest, count: bandCount)
    private(set) var levels = [Double](repeating: 0, count: bandCount)

    init?() {
        guard let transform = try? vDSP.DiscreteFourierTransform(
            previous: nil, count: Self.sampleCount, direction: .forward,
            transformType: .complexComplex, ofType: Float.self
        ) else { return nil }
        self.transform = transform
    }

    /// Feeds the newest `sampleCount` samples. Levels are 0...1, rising quickly and falling gently.
    mutating func update(samples: [Float], sampleRate: Double, elapsed: Double) {
        guard samples.count == Self.sampleCount, sampleRate > 0 else { return }
        let decibels = bandDecibels(samples, sampleRate: sampleRate)
        for band in decibels.indices {
            peaks[band] = max(decibels[band], peaks[band] - Self.peakFall * elapsed, Self.quietest)
        }
        let loudest = peaks.max() ?? Self.quietest
        // Per-second rates, so the motion looks the same however often this runs.
        let rise = 1 - exp(-elapsed / 0.025), fall = 1 - exp(-elapsed / 0.11)
        for band in decibels.indices {
            let top = max(peaks[band], loudest - Self.bandFloor, Self.quietest + Self.range)
            let target = pow(min(1, max(0, (decibels[band] - top) / Self.range + 1)), Self.contrast)
            levels[band] += (target - levels[band]) * (target > levels[band] ? rise : fall)
        }
    }

    private func bandDecibels(_ samples: [Float], sampleRate: Double) -> [Double] {
        let output = transform.transform(real: vDSP.multiply(samples, window), imaginary: zeros)
        let binWidth = sampleRate / Double(Self.sampleCount)
        return (0..<Self.bandCount).map { band in
            let first = max(1, Int((Self.bandEdges[band] / binWidth).rounded()))
            let last = min(Self.sampleCount / 2, max(first + 1, Int((Self.bandEdges[band + 1] / binWidth).rounded())))
            guard first < last else { return Self.quietest }
            var power = 0.0
            for bin in first..<last {
                power += Double(output.real[bin] * output.real[bin] + output.imaginary[bin] * output.imaginary[bin])
            }
            // Scaled so a full-volume tone sits near 0 dB.
            let scale = Double(Self.sampleCount) / 4
            return max(Self.quietest, 10 * log10(power / (scale * scale) + 1e-12))
        }
    }
}
