import AudioToolbox
import Combine
import CoreAudio
import Foundation

/// Watches the Mac's output volume through CoreAudio, so pressing a volume key (or changing it
/// any other way) briefly shows the level in the notch. Needs no permission and reads nothing else.
@MainActor
final class VolumeMonitor: ObservableObject {
    static let shared = VolumeMonitor()

    struct ControlAvailability: Equatable {
        var volume = false
        var mute = false
    }

    /// How long the level stays in the notch after the last change.
    nonisolated static let displaySeconds: TimeInterval = 1.5

    @Published private(set) var level: Float = 0
    @Published private(set) var isMuted = false
    @Published private(set) var isShowing = false
    @Published private(set) var controlAvailability = ControlAvailability()
    private(set) var lastChangedAt = Date.distantPast

    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var started = false
    private var hideTask: Task<Void, Never>?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var controlsListener: AudioObjectPropertyListenerBlock?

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
    private static var controlListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyControlList,
        mScope: kAudioObjectPropertyScopeGlobal,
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
        controlAvailability = ControlAvailability()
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
        controlsListener = changed
        AudioObjectAddPropertyListenerBlock(device, &Self.volumeAddress, .main, changed)
        AudioObjectAddPropertyListenerBlock(device, &Self.muteAddress, .main, changed)
        AudioObjectAddPropertyListenerBlock(device, &Self.controlListAddress, .main, changed)
    }

    private func detachFromDevice() {
        guard deviceID != kAudioObjectUnknown else { return }
        if let controlsListener {
            AudioObjectRemovePropertyListenerBlock(deviceID, &Self.volumeAddress, .main, controlsListener)
            AudioObjectRemovePropertyListenerBlock(deviceID, &Self.muteAddress, .main, controlsListener)
            AudioObjectRemovePropertyListenerBlock(deviceID, &Self.controlListAddress, .main, controlsListener)
        }
        controlsListener = nil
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
        let availability = ControlAvailability(
            volume: hasVolume && isSettable(Self.volumeAddress),
            mute: hasMute && isSettable(Self.muteAddress)
        )
        if availability != controlAvailability { controlAvailability = availability }
        return changed
    }

    private func isSettable(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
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
        guard AudioObjectSetPropertyData(deviceID, &Self.volumeAddress, 0, nil, size, &value) == noErr else {
            readCurrent()
            return
        }
        level = value
        let targetMuted = Self.shouldMute(forLevel: value)
        if targetMuted != isMuted, controlAvailability.mute {
            applyMute(targetMuted)
        }
        show()
    }

    func setMuted(_ muted: Bool) {
        guard deviceID != kAudioObjectUnknown else { return }
        guard applyMute(muted) else {
            readCurrent()
            return
        }
        show()
    }

    @discardableResult
    private func applyMute(_ muted: Bool) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectSetPropertyData(deviceID, &Self.muteAddress, 0, nil, size, &value) == noErr else { return false }
        isMuted = muted
        return true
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
