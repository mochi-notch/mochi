import AppKit
import CoreAudio
import os
import Synchronization

private nonisolated let logger = Logger(subsystem: "com.mktaher.mochi", category: "MusicLevels")

/// Follows one music player's sound and turns it into bar levels.
nonisolated protocol MusicListening: AnyObject, Sendable {
    /// Bar levels for right now, bass first. Nil while no sound is coming through.
    var levels: [Double]? { get }
    /// Starts following a player. Calling it again keeps the current session, or retries one that gave up.
    func listen(to bundleID: String, onStatus: @escaping @Sendable (MusicListeningStatus) -> Void)
    func stop()
}

nonisolated enum MusicListeningStatus: Equatable, Sendable {
    case off
    /// Listening, but nothing heard yet.
    case waiting
    case hearing
    /// Nothing came through after several tries: permission is off, or the sound plays on another device.
    case unavailable
}

/// Reads a player's output with a private Core Audio tap. The player keeps sounding as normal, no
/// microphone or speaker is opened, and samples only pass through a short buffer in memory.
///
/// macOS never says whether the user allowed this: a refused tap just delivers silence. So levels
/// count only once sound is heard, and the tap is rebuilt a few times before giving up. That also
/// covers a prompt still being read, a player that restarted, and a changed output device.
nonisolated final class PlayerAudioListener: MusicListening, @unchecked Sendable {
    private static let updatesPerSecond = 30.0
    /// Quiet for this long means the bars should stop following it.
    private static let silenceGrace = 3.0
    /// How long to wait for sound before each new try. After the last one it gives up.
    static let retryDelays = [4.0, 8.0, 20.0]

    /// Core Audio calls can block, on the permission prompt or a reconnecting headset, so all of
    /// them run here. Everything below except `published` belongs to this queue.
    private let queue = DispatchQueue(label: "com.mktaher.mochi.music-levels", qos: .userInitiated)
    private let published = OSAllocatedUnfairLock<[Double]?>(initialState: nil)

    private var bundleID: String?
    private var onStatus: (@Sendable (MusicListeningStatus) -> Void)?
    private var status = MusicListeningStatus.off
    private var timer: DispatchSourceTimer?
    private var tap: PlayerAudioTap?
    private var spectrum = MusicSpectrum()
    private var attempt = 0
    private var quietSince = 0.0
    private var lastTick = 0.0
    private var lastRouteCheck = 0.0

    var levels: [Double]? { published.withLock { $0 } }

    func listen(to bundleID: String, onStatus: @escaping @Sendable (MusicListeningStatus) -> Void) {
        queue.async { [self] in
            self.onStatus = onStatus
            guard self.bundleID != bundleID || timer == nil else { return }
            close()
            self.bundleID = bundleID
            attempt = 0
            spectrum = MusicSpectrum()
            setStatus(.waiting)
            openTap()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1 / Self.updatesPerSecond, leeway: .milliseconds(4))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            close()
            setStatus(.off)
        }
    }

    private func close() {
        timer?.cancel()
        timer = nil
        tap = nil
        bundleID = nil
        published.withLock { $0 = nil }
    }

    private func setStatus(_ newStatus: MusicListeningStatus) {
        guard status != newStatus else { return }
        status = newStatus
        logger.notice("Music levels: \(String(describing: newStatus), privacy: .public)")
        onStatus?(newStatus)
    }

    private func openTap() {
        // Release the old tap first; two at once would both hold the player's audio.
        tap = nil
        if let bundleID { tap = PlayerAudioTap(bundleID: bundleID) }
        // Read the clock afterwards: opening can wait on the permission prompt.
        let now = ProcessInfo.processInfo.systemUptime
        quietSince = now
        lastTick = now
        lastRouteCheck = now
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(0.25, max(0.001, now - lastTick))
        lastTick = now

        if let tap, tap.samples.soundedRecently(within: Int(tap.sampleRate * 0.25)) {
            quietSince = now
            attempt = 0
            setStatus(.hearing)
        }
        let quiet = now - quietSince

        if status == .hearing, quiet < Self.silenceGrace, let tap {
            if now - lastRouteCheck >= 1 {
                lastRouteCheck = now
                if tap.isOutdated {
                    logger.notice("Sound output changed; reconnecting")
                    openTap()
                    return
                }
            }
            if let samples = tap.samples.latest(MusicSpectrum.sampleCount, delayedBy: tap.outputDelay) {
                spectrum?.update(samples: samples, sampleRate: tap.sampleRate, elapsed: elapsed)
                let levels = spectrum?.levels
                published.withLock { $0 = levels }
            }
            return
        }

        published.withLock { $0 = nil }
        if status == .hearing { setStatus(.waiting) }
        guard quiet >= Self.retryDelays[min(attempt, Self.retryDelays.count - 1)] else { return }
        attempt += 1
        if attempt < Self.retryDelays.count {
            openTap()
        } else {
            close()
            setStatus(.unavailable)
        }
    }
}

/// A private tap on one player, open for as long as this object lives.
private nonisolated final class PlayerAudioTap {
    let samples = AudioSampleRing()
    private(set) var sampleRate = 48_000.0
    /// Samples between the tap and the ear, so the bars don't run ahead on Bluetooth.
    private(set) var outputDelay = 0

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let outputDevice: AudioObjectID?

    init?(bundleID: String) {
        outputDevice = Self.defaultOutputDevice()
        let processes = Self.audioProcesses(of: bundleID)
        guard !processes.isEmpty else {
            logger.notice("The player has no audio process yet")
            return nil
        }

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Mochi music bars"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard Self.succeeded(AudioHardwareCreateProcessTap(description, &tapID), "create tap"),
              let format = Self.format(of: tapID) else { return nil }
        guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mSampleRate > 0 else {
            logger.error("Unexpected tap format")
            return nil
        }
        sampleRate = format.mSampleRate

        // Only the tap: adding the output device could open a headset's microphone too.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mochi music bars",
            kAudioAggregateDeviceUIDKey: "com.mktaher.mochi.music-bars.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[String: Any]](),
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        guard Self.succeeded(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "create device") else { return nil }

        let samples = samples
        guard Self.succeeded(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil, { _, input, _, _, _ in
            samples.write(input)
        }), "create reader"), Self.succeeded(AudioDeviceStart(deviceID, procID), "start reader") else { return nil }

        if let outputDevice {
            outputDelay = Int(min(2, Self.latency(of: outputDevice)) * sampleRate)
        }
        logger.notice("Listening at \(Int(self.sampleRate)) Hz, \(processes.count) process(es), delay \(self.outputDelay) samples")
    }

    deinit {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
    }

    /// The output device or its sample rate changed since this tap was made.
    var isOutdated: Bool {
        Self.defaultOutputDevice() != outputDevice || Self.format(of: tapID)?.mSampleRate != sampleRate
    }

    // MARK: Core Audio properties

    private static func succeeded(_ status: OSStatus, _ step: String) -> Bool {
        if status != noErr { logger.error("Could not \(step, privacy: .public): \(status)") }
        return status == noErr
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value>(_ address: AudioObjectPropertyAddress, of object: AudioObjectID, into value: Value) -> Value? {
        var address = address, value = value
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    private static func objects(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> [AudioObjectID] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func format(of tap: AudioObjectID) -> AudioStreamBasicDescription? {
        read(address(kAudioTapPropertyFormat), of: tap, into: AudioStreamBasicDescription())
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        read(address(kAudioHardwarePropertyDefaultOutputDevice), of: AudioObjectID(kAudioObjectSystemObject), into: AudioObjectID(0))
    }

    /// The player's own audio processes, including any helpers that share its bundle identifier.
    private static func audioProcesses(of bundleID: String) -> [AudioObjectID] {
        objects(address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID(kAudioObjectSystemObject)).filter { process in
            var bundle = address(kAudioProcessPropertyBundleID)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(process, &bundle, 0, nil, &size, &name) == noErr,
                  let name = name?.takeRetainedValue() as String? else { return false }
            return name == bundleID || name.hasPrefix(bundleID + ".")
        }
    }

    /// Seconds between sound leaving the player and reaching the ear.
    private static func latency(of device: AudioObjectID) -> Double {
        let output = kAudioObjectPropertyScopeOutput
        var frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .reduce(0.0) { $0 + Double(read(address($1, output), of: device, into: UInt32(0)) ?? 0) }
        if let stream = objects(address(kAudioDevicePropertyStreams, output), of: device).first {
            frames += Double(read(address(kAudioStreamPropertyLatency), of: stream, into: UInt32(0)) ?? 0)
        }
        let rate = read(address(kAudioDevicePropertyNominalSampleRate), of: device, into: Float64(0)) ?? 0
        return rate > 0 ? frames / rate : 0
    }
}

/// The last few seconds of sound, mixed to mono by a single audio callback writer.
nonisolated final class AudioSampleRing: @unchecked Sendable {
    private static let capacity = 1 << 18
    private let storage: UnsafeMutablePointer<Atomic<UInt32>>
    private var written = 0
    private let publishedEnd = Atomic(0)
    private let oldestReadable = Atomic(0)
    private let lastSound = Atomic(0)

    init() {
        storage = .allocate(capacity: Self.capacity)
        for index in 0..<Self.capacity {
            (storage + index).initialize(to: Atomic(0))
        }
    }

    deinit {
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
    }

    func write(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, first.mNumberChannels > 0 else { return }
        let floatBytes = MemoryLayout<Float>.size
        let frames = Int(first.mDataByteSize) / floatBytes / Int(first.mNumberChannels)
        guard frames > 0, frames <= Self.capacity else { return }
        let end = written + frames
        if end > Self.capacity { oldestReadable.store(end - Self.capacity, ordering: .relaxed) }
        var audibleEnd = 0
        if let firstData = first.mData {
            let values = firstData.assumingMemoryBound(to: Float.self)
            if buffers.count == 1, first.mNumberChannels == 1 {
                for frame in 0..<frames {
                    // The general mix starts at +0, which also determines the sign of zero.
                    append(0 + values[frame], audibleEnd: &audibleEnd)
                }
            } else if buffers.count == 1, first.mNumberChannels == 2 {
                for frame in 0..<frames {
                    append(((0 + values[frame * 2]) + values[frame * 2 + 1]) / 2, audibleEnd: &audibleEnd)
                }
            } else if first.mNumberChannels == 1, buffers.count == 2,
                      buffers[1].mNumberChannels == 1,
                      Int(buffers[1].mDataByteSize) / floatBytes >= frames,
                      let secondData = buffers[1].mData {
                let second = secondData.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    append(((0 + values[frame]) + second[frame]) / 2, audibleEnd: &audibleEnd)
                }
            } else {
                mixGeneral(buffers, frames: frames, audibleEnd: &audibleEnd)
            }
        } else {
            mixGeneral(buffers, frames: frames, audibleEnd: &audibleEnd)
        }
        if audibleEnd > 0 { lastSound.store(audibleEnd, ordering: .relaxed) }
        publishedEnd.store(end, ordering: .releasing)
    }

    private func mixGeneral(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, audibleEnd: inout Int) {
        for frame in 0..<frames {
            var sum: Float = 0
            var channels: Float = 0
            for buffer in buffers {
                let count = Int(buffer.mNumberChannels)
                guard let data = buffer.mData,
                      (frame + 1) * count * MemoryLayout<Float>.size <= Int(buffer.mDataByteSize) else { continue }
                let values = data.assumingMemoryBound(to: Float.self)
                for channel in 0..<count { sum += values[frame * count + channel] }
                channels += Float(count)
            }
            let sample = channels > 0 ? sum / channels : 0
            append(sample, audibleEnd: &audibleEnd)
        }
    }

    @inline(__always)
    private func append(_ sample: Float, audibleEnd: inout Int) {
        (storage + (written & (Self.capacity - 1))).pointee.store(sample.bitPattern, ordering: .releasing)
        written += 1
        if abs(sample) > 0.00001 { audibleEnd = written }
    }

    func soundedRecently(within count: Int) -> Bool {
        let end = publishedEnd.load(ordering: .acquiring)
        let sound = lastSound.load(ordering: .relaxed)
        return sound > 0 && end - sound <= count
    }

    /// `count` samples ending `delay` samples ago. Nil until that much has been heard.
    func latest(_ count: Int, delayedBy delay: Int) -> [Float]? {
        let end = publishedEnd.load(ordering: .acquiring)
        let start = end - max(0, delay) - count
        guard start >= 0, end - start <= Self.capacity else { return nil }
        let samples = (0..<count).map { offset in
            let sample = storage + ((start + offset) & (Self.capacity - 1))
            return Float(bitPattern: sample.pointee.load(ordering: .acquiring))
        }
        // Acquiring an overwritten sample also observes the writer's earlier boundary update.
        guard start >= oldestReadable.load(ordering: .relaxed) else { return nil }
        return samples
    }
}
