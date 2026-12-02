import AppKit
import ApplicationServices
import Combine
import os

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "VolumeKeyInterceptor")

/// When popup replacement is on, Mochi handles volume, mute and display brightness
/// before macOS sees the keys, changes the level itself, and only the notch shows it.
/// Needs Accessibility permission. If Mochi quits, the keys go straight back to macOS.
@MainActor
final class VolumeKeyInterceptor: ObservableObject {
    static let shared = VolumeKeyInterceptor()

    enum Status: Equatable {
        case off
        case needsPermission
        case active
    }

    @Published private(set) var status: Status = .off

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionPoll: Timer?
    private var consumedKeys: Set<VolumeKey> = []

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
        guard tap == nil else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: promptIfNeeded] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            status = .needsPermission
            waitForPermission()
            return
        }
        permissionPoll?.invalidate()
        permissionPoll = nil

        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED: media and special keys
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: volumeKeyTapCallback,
            userInfo: nil
        ) else {
            logger.error("Could not create the volume and brightness key tap")
            status = .needsPermission
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        runLoopSource = source
        status = .active
        logger.info("Handling the volume and brightness keys")
    }

    private func stop() {
        permissionPoll?.invalidate()
        permissionPoll = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        consumedKeys.removeAll()
        runLoopSource = nil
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
    }

    fileprivate func reenableTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    // MARK: Key decoding

    enum VolumeKey: Hashable {
        case up, down, mute, brightnessUp, brightnessDown
    }

    /// Reads a media-key event's data: which key, and whether it's going down.
    nonisolated static func decode(data1: Int) -> (key: VolumeKey, isDown: Bool)? {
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
        return (key, keyState == 0xA)
    }

    /// Handles a press. Option+Shift gives fine steps, like macOS, as does the setting.
    @discardableResult
    func handle(_ key: VolumeKey, modifiers: NSEvent.ModifierFlags) -> Bool {
        let volume = VolumeMonitor.shared
        let fine = MochiPreferences.bool(MochiPreferences.fineVolumeStepsKey, default: false)
            || modifiers.isSuperset(of: [.option, .shift])
        switch key {
        case .up: volume.step(up: true, fine: fine)
        case .down: volume.step(up: false, fine: fine)
        case .mute: volume.setMuted(!volume.isMuted)
        case .brightnessUp, .brightnessDown:
            return BrightnessMonitor.shared.step(
                up: key == .brightnessUp,
                fine: modifiers.isSuperset(of: [.option, .shift])
            )
        }
        return true
    }

    /// Pair releases with consumed presses, including repeated key-down events.
    func intercept(_ key: VolumeKey, isDown: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isDown else { return consumedKeys.remove(key) != nil }
        let handled = handle(key, modifiers: modifiers)
        if handled { consumedKeys.insert(key) }
        return handled || consumedKeys.contains(key)
    }
}

/// Consume handled level keys; unsupported brightness control falls back to macOS.
nonisolated private func volumeKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { VolumeKeyInterceptor.shared.reenableTap() }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14,
          let nsEvent = NSEvent(cgEvent: event),
          nsEvent.subtype.rawValue == 8,
          let decoded = VolumeKeyInterceptor.decode(data1: nsEvent.data1) else {
        return Unmanaged.passUnretained(event)
    }
    let modifiers = nsEvent.modifierFlags
    let handled = MainActor.assumeIsolated {
        VolumeKeyInterceptor.shared.intercept(decoded.key, isDown: decoded.isDown, modifiers: modifiers)
    }
    return handled ? nil : Unmanaged.passUnretained(event)
}
