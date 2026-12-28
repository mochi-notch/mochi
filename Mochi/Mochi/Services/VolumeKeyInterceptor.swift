import AppKit
import ApplicationServices
import Combine
import os
import Synchronization

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "VolumeKeyInterceptor")

/// When popup replacement is on, Mochi handles volume, mute and display brightness
/// before macOS sees the keys, changes the level itself, and only the notch shows it.
/// Needs Accessibility permission. If Mochi quits, the keys go straight back to macOS.
///
/// WHY a separate thread: an active tap at the HID level sits in front of every input event
/// on the Mac. While macOS waits for the tap's answer, the keyboard and mouse wait too. The tap
/// therefore runs on its own thread and answers at once from `VolumeKeyGate`; the volume and
/// brightness changes themselves happen later on the main thread.
@MainActor
final class VolumeKeyInterceptor: ObservableObject {
    static let shared = VolumeKeyInterceptor()

    enum Status: Equatable {
        case off
        case needsPermission
        case active
    }

    @Published private(set) var status: Status = .off

    private var tapThread: VolumeKeyTapThread?
    private var permissionPoll: Timer?
    private var screenObserver: NSObjectProtocol?
    private var wakeObserver: MochiWakeObserver?
    private var volumeAvailability: AnyCancellable?

    /// Matches the setting: starts or stops intercepting.
    func applySetting() {
        if MochiPreferences.bool(MochiPreferences.replaceVolumeHUDKey, default: false) {
            start(promptIfNeeded: false)
        } else {
            stop()
        }
    }

    /// Turned on from Settings: asks macOS for Accessibility permission if needed.
    func enable() {
        UserDefaults.standard.set(true, forKey: MochiPreferences.replaceVolumeHUDKey)
        start(promptIfNeeded: true)
    }

    func disable() {
        UserDefaults.standard.set(false, forKey: MochiPreferences.replaceVolumeHUDKey)
        stop()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func start(promptIfNeeded: Bool) {
        guard tapThread == nil else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: promptIfNeeded] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            status = .needsPermission
            waitForPermission()
            return
        }
        permissionPoll?.invalidate()
        permissionPoll = nil

        let gate = VolumeKeyGate()
        gate.setBrightnessAvailable(BrightnessMonitor.shared.canControl)
        let volumeAvailability = VolumeMonitor.shared.$controlAvailability.sink { availability in
            gate.setVolumeAvailability(volume: availability.volume, mute: availability.mute)
        }
        guard let thread = VolumeKeyTapThread.start(gate: gate) else {
            logger.error("Could not create the volume and brightness key tap")
            status = .needsPermission
            return
        }
        tapThread = thread
        self.volumeAvailability = volumeAvailability
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { VolumeKeyInterceptor.shared.refreshBrightnessAvailability() }
            }
        }
        wakeObserver = MochiWakeObserver(center: .default) { [weak self] in self?.refreshBrightnessAvailability() }
        status = .active
        logger.info("Handling the volume and brightness keys")
    }

    /// Brightness keys are only swallowed while Mochi can actually change the built-in display.
    private func refreshBrightnessAvailability() {
        tapThread?.gate.setBrightnessAvailable(BrightnessMonitor.shared.canControl)
    }

    private func stop() {
        permissionPoll?.invalidate()
        permissionPoll = nil
        tapThread?.stop()
        tapThread = nil
        volumeAvailability = nil
        wakeObserver = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        status = .off
    }

    /// Accessibility is granted in System Settings; start as soon as it is.
    private func waitForPermission() {
        guard permissionPoll == nil else { return }
        permissionPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                self.permissionPoll?.invalidate()
                self.permissionPoll = nil
                self.applySetting()
            }
        }
        permissionPoll?.tolerance = 0.2
    }

    // MARK: Key decoding

    nonisolated enum VolumeKey: Int, Sendable {
        case up, down, mute, brightnessUp, brightnessDown
    }

    /// Reads a media-key event's data: which key, and whether it's going down.
    nonisolated static func decode(data1: Int) -> (key: VolumeKey, isDown: Bool, isRepeat: Bool)? {
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0xFF00) >> 8
        let key: VolumeKey
        switch keyCode {
        case 0: key = .up        // NX_KEYTYPE_SOUND_UP
        case 1: key = .down      // NX_KEYTYPE_SOUND_DOWN
        case 2: key = .brightnessUp    // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: key = .brightnessDown  // NX_KEYTYPE_BRIGHTNESS_DOWN
        case 7: key = .mute      // NX_KEYTYPE_MUTE
        default: return nil
        }
        return (key, keyState == 0xA, data1 & 1 != 0)
    }

    /// Handles a press on the main thread, after the tap has already answered macOS.
    /// Option+Shift gives fine steps, like macOS, as does the setting.
    fileprivate func handle(_ key: VolumeKey, modifiers: NSEvent.ModifierFlags, gate: VolumeKeyGate) {
        guard tapThread?.gate === gate, gate.canHandle(key) else { return }
        let volume = VolumeMonitor.shared
        let fine = MochiPreferences.bool(MochiPreferences.fineVolumeStepsKey, default: false)
            || modifiers.isSuperset(of: [.option, .shift])
        switch key {
        case .up: volume.step(up: true, fine: fine)
        case .down: volume.step(up: false, fine: fine)
        case .mute: volume.setMuted(!volume.isMuted)
        case .brightnessUp, .brightnessDown:
            let didStep = BrightnessMonitor.shared.step(
                up: key == .brightnessUp,
                fine: modifiers.isSuperset(of: [.option, .shift])
            )
            if !didStep { gate.setBrightnessAvailable(false) }
        }
    }
}

/// Decides, without the main thread, whether the tap swallows a key. Thread-safe.
nonisolated final class VolumeKeyGate: @unchecked Sendable {
    private let volumeAvailable = Atomic(false)
    private let muteAvailable = Atomic(false)
    private let brightnessAvailable = Atomic(false)
    // Only the tap thread changes the decisions for keys that are already held.
    private var consumedKeys: UInt8 = 0

    func setVolumeAvailability(volume: Bool, mute: Bool) {
        volumeAvailable.store(volume, ordering: .relaxed)
        muteAvailable.store(mute, ordering: .relaxed)
    }

    func setBrightnessAvailable(_ available: Bool) {
        brightnessAvailable.store(available, ordering: .relaxed)
    }

    func canHandle(_ key: VolumeKeyInterceptor.VolumeKey) -> Bool {
        switch key {
        case .up, .down: volumeAvailable.load(ordering: .relaxed)
        case .mute: muteAvailable.load(ordering: .relaxed)
        case .brightnessUp, .brightnessDown: brightnessAvailable.load(ordering: .relaxed)
        }
    }

    /// Presses Mochi can handle are swallowed (repeats included); a release is swallowed only
    /// when its press was, so macOS never sees half of a key press.
    func shouldSwallow(_ key: VolumeKeyInterceptor.VolumeKey, isDown: Bool, isRepeat: Bool = false) -> Bool {
        let bit = UInt8(1) << key.rawValue
        let wasConsumed = consumedKeys & bit != 0
        guard isDown else {
            consumedKeys &= ~bit
            return wasConsumed
        }
        // A new press is judged afresh even if the last release never arrived.
        if isRepeat { return wasConsumed }
        let swallow = canHandle(key)
        if swallow { consumedKeys |= bit } else { consumedKeys &= ~bit }
        return swallow
    }
}

/// Owns the event tap and the thread whose run loop serves it.
nonisolated final class VolumeKeyTapThread: @unchecked Sendable {
    let gate: VolumeKeyGate
    private(set) var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    private init(gate: VolumeKeyGate) {
        self.gate = gate
    }

    /// Creates the tap and starts serving it on a dedicated thread. Nil if macOS refuses the tap.
    static func start(gate: VolumeKeyGate) -> VolumeKeyTapThread? {
        let owner = VolumeKeyTapThread(gate: gate)
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED: media and special keys
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: volumeKeyTapCallback,
            userInfo: Unmanaged.passUnretained(owner).toOpaque()
        ) else { return nil }
        owner.tap = tap

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [owner] in
            guard let tap = owner.tap else { ready.signal(); return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            owner.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        thread.name = "com.mktaher.mochi.volume-key-tap"
        thread.qualityOfService = .userInteractive
        owner.thread = thread
        thread.start()
        ready.wait()
        return owner
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tap = nil
        runLoop = nil
        thread = nil
    }
}

/// Runs on the tap thread. Answers macOS immediately; the level change is queued to the main thread.
nonisolated private func volumeKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let owner = Unmanaged<VolumeKeyTapThread>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14,
          let nsEvent = NSEvent(cgEvent: event),
          nsEvent.subtype.rawValue == 8,
          let decoded = VolumeKeyInterceptor.decode(data1: nsEvent.data1) else {
        return Unmanaged.passUnretained(event)
    }
    guard owner.gate.shouldSwallow(decoded.key, isDown: decoded.isDown, isRepeat: decoded.isRepeat) else {
        return Unmanaged.passUnretained(event)
    }
    if decoded.isDown, owner.gate.canHandle(decoded.key) {
        let key = decoded.key
        let modifiers = nsEvent.modifierFlags
        let gate = owner.gate
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                VolumeKeyInterceptor.shared.handle(key, modifiers: modifiers, gate: gate)
            }
        }
    }
    return nil
}
