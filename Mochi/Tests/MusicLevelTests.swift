import CoreAudio
import XCTest
@testable import Mochi

@MainActor
final class MusicSpectrumTests: XCTestCase {
    private func tone(_ frequency: Double, amplitude: Float = 0.5) -> [Float] {
        (0..<MusicSpectrum.sampleCount).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    private func levels(_ samples: [Float], updates: Int = 30) throws -> [Double] {
        var spectrum = try XCTUnwrap(MusicSpectrum())
        for _ in 0..<updates { spectrum.update(samples: samples, sampleRate: 48_000, elapsed: 1 / 30) }
        return spectrum.levels
    }

    func testEachToneLiftsItsOwnBar() throws {
        for (band, frequency) in [70.0, 230, 700, 2100, 6500].enumerated() {
            let levels = try levels(tone(frequency))
            XCTAssertEqual(levels.firstIndex(of: levels.max() ?? 0), band, "\(frequency) Hz")
            XCTAssertGreaterThan(levels[band], 0.9)
            for other in levels.indices where other != band { XCTAssertLessThan(levels[other], 0.4) }
        }
    }

    func testSilenceStaysFlat() throws {
        XCTAssertEqual(try levels([Float](repeating: 0, count: MusicSpectrum.sampleCount)).max() ?? 1, 0, accuracy: 0.001)
    }

    func testQuietAndLoudPlaybackLookAlike() throws {
        let loud = try levels(tone(700, amplitude: 0.8)), quiet = try levels(tone(700, amplitude: 0.05))
        XCTAssertEqual(loud[2], quiet[2], accuracy: 0.02)
    }

    func testBarsJumpUpFasterThanTheyFall() throws {
        var spectrum = try XCTUnwrap(MusicSpectrum())
        spectrum.update(samples: tone(700), sampleRate: 48_000, elapsed: 1 / 30)
        let risen = spectrum.levels[2]
        XCTAssertGreaterThan(risen, 0.6)
        spectrum.update(samples: [Float](repeating: 0, count: MusicSpectrum.sampleCount), sampleRate: 48_000, elapsed: 1 / 30)
        XCTAssertGreaterThan(spectrum.levels[2], risen * 0.6)
    }

    func testLevelsSpreadOverAnyNumberOfBars() {
        let levels = [1, 0.5, 0, 0.5, 1]
        XCTAssertEqual((0..<5).map { WaveformLevels.height(index: $0, count: 5, levels: levels, availableHeight: 20) }, [20, 10, 2, 10, 20])
        XCTAssertEqual(WaveformLevels.height(index: 3, count: 4, levels: levels, availableHeight: 20), 20)
        XCTAssertEqual(WaveformLevels.height(index: 0, count: 1, levels: levels, availableHeight: 20), 2)
        XCTAssertEqual(WaveformLevels.height(index: 0, count: 4, levels: [], availableHeight: 20), 2)
        XCTAssertEqual(WaveformLevels.height(index: 0, count: 4, levels: [7], availableHeight: 20), 20)
    }
}

@MainActor
final class AudioSampleRingTests: XCTestCase {
    private func write(_ samples: [Float], channels: UInt32, to ring: AudioSampleRing) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
            ))
            ring.write(&list)
        }
    }

    func testMixesStereoAndReadsBackWithADelay() {
        let ring = AudioSampleRing()
        XCTAssertNil(ring.latest(1, delayedBy: 0))
        write([0.2, 0.4, 0.6, 0.8, 1, 0], channels: 2, to: ring)
        let newest = ring.latest(2, delayedBy: 0) ?? []
        XCTAssertEqual(newest.count, 2)
        XCTAssertEqual(newest[0], 0.7, accuracy: 0.0001)
        XCTAssertEqual(newest[1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(ring.latest(1, delayedBy: 2)?.first ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertNil(ring.latest(2, delayedBy: 2))
    }

    func testOnlyRecentAudibleSamplesCountAsSound() {
        let ring = AudioSampleRing()
        write([0, 0, 0], channels: 1, to: ring)
        XCTAssertFalse(ring.soundedRecently(within: 10))
        write([0.5, 0, 0], channels: 1, to: ring)
        XCTAssertTrue(ring.soundedRecently(within: 10))
        write([Float](repeating: 0, count: 20), channels: 1, to: ring)
        XCTAssertFalse(ring.soundedRecently(within: 10))
    }

    func testKeepsWorkingAfterWrappingAround() {
        let ring = AudioSampleRing()
        let block = (0..<100_003).map { Float($0 % 97) / 97 }
        for _ in 0..<8 { write(block, channels: 1, to: ring) }
        XCTAssertEqual(ring.latest(1000, delayedBy: 0), Array(block.suffix(1000)))
    }

    func testCommonLayoutsMatchTheGeneralMixBitForBit() {
        let left: [Float] = [-0.0, 0.1, -0.9, .greatestFiniteMagnitude, .infinity, .nan, .leastNonzeroMagnitude]
        let right: [Float] = [-0.0, -0.3, 0.5, .greatestFiniteMagnitude, -.infinity, 1, .leastNonzeroMagnitude]
        let expected = zip(left, right).map { first, second -> UInt32 in
            var sum: Float = 0
            sum += first
            sum += second
            return (sum / 2).bitPattern
        }

        let interleaved = AudioSampleRing()
        write(zip(left, right).flatMap { first, second in [first, second] }, channels: 2, to: interleaved)
        XCTAssertEqual(interleaved.latest(left.count, delayedBy: 0)?.map(\.bitPattern), expected)

        let planar = AudioSampleRing()
        writePlanar(left, right, to: planar)
        XCTAssertEqual(planar.latest(left.count, delayedBy: 0)?.map(\.bitPattern), expected)

        let mono = AudioSampleRing()
        write(left, channels: 1, to: mono)
        XCTAssertEqual(mono.latest(left.count, delayedBy: 0)?.map(\.bitPattern), left.map { (0 + $0).bitPattern })
    }

    func testShortOrMissingPlanesAndMultichannelKeepGeneralMixing() {
        let shortPlane = AudioSampleRing()
        writePlanar([0.25, 0.5, 0.75], [0.75], to: shortPlane)
        XCTAssertEqual(shortPlane.latest(3, delayedBy: 0), [0.5, 0.5, 0.75])

        let missingPlane = AudioSampleRing()
        writePlanar([0.25, 0.5, 0.75], nil, to: missingPlane)
        XCTAssertEqual(missingPlane.latest(3, delayedBy: 0), [0.25, 0.5, 0.75])

        let surround = AudioSampleRing()
        write([0.25, 0.5, 0.75, -0.25, -0.5, -0.75], channels: 3, to: surround)
        XCTAssertEqual(surround.latest(2, delayedBy: 0), [0.5, -0.5])
    }

    private func writePlanar(_ left: [Float], _ right: [Float]?, to ring: AudioSampleRing) {
        var left = left
        var rightSamples = right ?? []
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { list.unsafeMutablePointer.deallocate() }
        left.withUnsafeMutableBytes { first in
            rightSamples.withUnsafeMutableBytes { second in
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(first.count), mData: first.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(second.count),
                                      mData: right == nil ? nil : second.baseAddress)
                ring.write(list.unsafePointer)
            }
        }
    }
}

@MainActor
final class MusicLevelServiceTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private let listener = FakeListener()

    override func setUp() async throws {
        suiteName = "MusicLevelServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func makeService(enabled: Bool) -> MusicLevelService {
        if enabled { defaults.set(true, forKey: MochiPreferences.musicBarsFollowAudioKey) }
        return MusicLevelService(listener: listener, defaults: defaults, stopDelay: .milliseconds(30))
    }

    func testNeverListensUnlessTheUserTurnsItOn() {
        let service = makeService(enabled: false)
        service.trackChanged(to: .spotify)
        service.setViewer(UUID(), isWatching: true)
        XCTAssertEqual(listener.log, [])
        XCTAssertNil(service.levels)

        defaults.set(true, forKey: MochiPreferences.musicBarsFollowAudioKey)
        service.settingChanged()
        XCTAssertEqual(listener.log, ["com.spotify.client"])
        XCTAssertEqual(service.levels, [1])
        defaults.set(false, forKey: MochiPreferences.musicBarsFollowAudioKey)
        service.settingChanged()
        XCTAssertEqual(listener.log, ["com.spotify.client", "stop"])
        XCTAssertNil(service.levels)
    }

    func testListensOnlyWhileAWaveformIsMoving() async throws {
        let service = makeService(enabled: true), viewer = UUID()
        service.trackChanged(to: .appleMusic)
        XCTAssertEqual(listener.log, [])
        service.setViewer(viewer, isWatching: true)
        XCTAssertEqual(listener.log, ["com.apple.Music"])
        service.setViewer(viewer, isWatching: false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(listener.log, ["com.apple.Music", "stop"])
    }

    func testSwappingWaveformsDoesNotInterruptListening() async throws {
        let service = makeService(enabled: true), closed = UUID(), open = UUID()
        service.trackChanged(to: .spotify)
        service.setViewer(closed, isWatching: true)
        service.setViewer(closed, isWatching: false)
        service.setViewer(open, isWatching: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(listener.log.contains("stop"))
    }

    func testSettingsKeepsExplainingThatNothingWasHeard() async throws {
        let service = makeService(enabled: true)
        service.trackChanged(to: .spotify)
        service.setViewer(UUID(), isWatching: true)
        listener.report(.unavailable)
        try await Task.sleep(for: .milliseconds(50))
        listener.report(.off)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.status, .unavailable)
        listener.report(.hearing)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.status, .hearing)
    }
}

private nonisolated final class FakeListener: MusicListening, @unchecked Sendable {
    private(set) var log: [String] = []
    private var onStatus: (@Sendable (MusicListeningStatus) -> Void)?
    var levels: [Double]? { [1] }

    func listen(to bundleID: String, onStatus: @escaping @Sendable (MusicListeningStatus) -> Void) {
        self.onStatus = onStatus
        if log.last != bundleID { log.append(bundleID) }
    }

    func stop() { log.append("stop") }
    func report(_ status: MusicListeningStatus) { onStatus?(status) }
}

@MainActor
final class WaveformBarsViewTests: XCTestCase {
    private func makeView(active: Bool, followsAudio: Bool, levels: [Double]?) -> WaveformBarsView {
        let view = WaveformBarsView()
        view.liveLevels = { levels }
        view.frame = NSRect(x: 0, y: 0, width: 18, height: 20)
        view.configuration = WaveformBars(barCount: 5, palette: .fallback, isActive: active, isPaused: false, followsAudio: followsAudio)
        view.layout()
        return view
    }

    func testBarsFollowLiveLevelsOnlyWhenPlayingAndTurnedOn() {
        let levels = [1, 0.5, 0, 0.5, 1]
        XCTAssertEqual(makeView(active: true, followsAudio: true, levels: levels).barHeights, [20, 10, 2, 10, 20])
        XCTAssertEqual(makeView(active: false, followsAudio: true, levels: levels).barHeights, [2, 2, 2, 2, 2])
        XCTAssertNotEqual(makeView(active: true, followsAudio: false, levels: levels).barHeights, [20, 10, 2, 10, 20])
    }

    func testBarsKeepMovingWhenNothingCanBeHeard() {
        let view = makeView(active: true, followsAudio: true, levels: nil)
        view.draw(at: 1)
        let first = view.barHeights
        view.draw(at: 1.2)
        XCTAssertNotEqual(view.barHeights, first)
    }

    func testBarsLetClicksThrough() {
        XCTAssertNil(makeView(active: true, followsAudio: false, levels: nil).hitTest(NSPoint(x: 5, y: 5)))
    }
}
