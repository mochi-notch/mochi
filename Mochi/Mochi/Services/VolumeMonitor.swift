import AudioToolbox
import Combine
import CoreAudio
import Foundation

/// Watches the Mac's output volume through CoreAudio, so pressing a volume key (or changing it
/// any other way) briefly shows the level in the notch. Needs no permission and reads nothing else.
@MainActor
final class VolumeMonitor: ObservableObject {
    static let shared = VolumeMonitor()

    /// How long the level stays in the notch after the last change.
    nonisolated static let displaySeconds: TimeInterval = 1.5

    @Published private(set) var level: Float = 0
    @Published private(set) var isMuted = false
    @Published private(set) var isShowing = false
    private(set) var lastChangedAt = Date.distantPast

    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var started = false
    private var hideTask: Task<Void, Never>?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var muteListener: AudioObjectPropertyListenerBlock?

    private static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    func start() {
        guard !started, NSClassFromString("XCTestCase") == nil else { return }
        started = true
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultDevice() }
        }
        deviceListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultDeviceAddress, .main, listener)
        attachToDefaultDevice()
    }

    private func attachToDefaultDevice() {
        detachFromDevice()
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &Self.defaultDeviceAddress, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return }
        deviceID = device
        readCurrent()

        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeDidChange() }
        }
        volumeListener = changed
        muteListener = changed
        AudioObjectAddPropertyListenerBlock(device, &Self.volumeAddress, .main, changed)
        AudioObjectAddPropertyListenerBlock(device, &Self.muteAddress, .main, changed)
    }

    private func detachFromDevice() {
        guard deviceID != kAudioObjectUnknown else { return }
        if let volumeListener {
            AudioObjectRemovePropertyListenerBlock(deviceID, &Self.volumeAddress, .main, volumeListener)
        }
        if let muteListener {
            AudioObjectRemovePropertyListenerBlock(deviceID, &Self.muteAddress, .main, muteListener)
        }
        volumeListener = nil
        muteListener = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
    }

    @discardableResult
    private func readCurrent() -> Bool {
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let hasVolume = AudioObjectGetPropertyData(deviceID, &Self.volumeAddress, 0, nil, &size, &volume) == noErr
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(deviceID, &Self.muteAddress, 0, nil, &size, &mute) == noErr
        let newLevel = hasVolume ? volume : level
        let newMuted = hasMute ? mute != 0 : isMuted
        let changed = newLevel != level || newMuted != isMuted
        level = newLevel
        isMuted = newMuted
        return changed
    }

    private func volumeDidChange() {
        guard readCurrent() else { return }
        show()
    }

    // MARK: Changing the volume (used when Mochi handles the volume keys)

    /// Sets the output volume (0...1), muting at zero and unmuting above it, then shows the level.
    func setLevel(_ newLevel: Float) {
        guard deviceID != kAudioObjectUnknown else { return }
        var value = Float32(min(1, max(0, newLevel)))
        let size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectSetPropertyData(deviceID, &Self.volumeAddress, 0, nil, size, &value) == noErr {
            level = value
            let targetMuted = Self.shouldMute(forLevel: value)
            if targetMuted != isMuted {
                applyMute(targetMuted)
            }
        }
        show()
    }

    func setMuted(_ muted: Bool) {
        guard deviceID != kAudioObjectUnknown else { return }
        applyMute(muted)
        show()
    }

    private func applyMute(_ muted: Bool) {
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectSetPropertyData(deviceID, &Self.muteAddress, 0, nil, size, &value) == noErr {
            isMuted = muted
        }
    }

    /// One press of volume up/down. Normal steps are 1/16 (like macOS); fine steps are 1/64.
    func step(up: Bool, fine: Bool) {
        setLevel(Self.steppedLevel(level, up: up, fine: fine))
    }

    nonisolated static func steppedLevel(_ level: Float, up: Bool, fine: Bool) -> Float {
        let step = stepSize(fine: fine)
        let snapped = (level / step).rounded() * step
        return min(1, max(0, snapped + (up ? step : -step)))
    }

    /// CoreAudio's minimum virtual main volume (0.0) can still leak faint audio on speakers,
    /// so reaching zero also engages mute (matching macOS).
    nonisolated static func shouldMute(forLevel level: Float) -> Bool {
        level <= 0.001
    }

    nonisolated static func stepSize(fine: Bool) -> Float {
        fine ? 1.0 / 64.0 : 1.0 / 16.0
    }

    func show() {
        lastChangedAt = Date()
        isShowing = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.displaySeconds))
            guard !Task.isCancelled else { return }
            self?.isShowing = false
        }
    }
}
