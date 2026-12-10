import AppKit
import Combine
import Darwin

/// Adjusts the built-in display without the system HUD. Only explicit key presses
/// show the indicator; automatic brightness changes never open or prolong it.
@MainActor
final class BrightnessMonitor: ObservableObject {
    // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
    nonisolated deinit {}
    static let shared = BrightnessMonitor()
    @Published private(set) var level: Float = 0
    @Published private(set) var isShowing = false
    private(set) var lastChangedAt = Date.distantPast

    private typealias ReadBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias WriteBrightness = @convention(c) (UInt32, Float) -> Int32
    private var framework: UnsafeMutableRawPointer?
    private var readLevel: () -> Float?
    private var writeLevel: (Float) -> Bool
    private var hideTask: Task<Void, Never>?

    init(
        readLevel: @escaping () -> Float? = { nil },
        writeLevel: @escaping (Float) -> Bool = { _ in false }
    ) {
        self.readLevel = readLevel
        self.writeLevel = writeLevel
    }

    private static var builtInDisplayID: UInt32? {
        NSScreen.screens.first(where: { $0.isBuiltIn })?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
    }

    func start() {
        guard framework == nil, NSClassFromString("XCTestCase") == nil else { return }
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) else { return }
        guard let getter = dlsym(handle, "DisplayServicesGetBrightness"),
              let setter = dlsym(handle, "DisplayServicesSetBrightness") else {
            dlclose(handle)
            return
        }
        framework = handle
        let read = unsafeBitCast(getter, to: ReadBrightness.self)
        let write = unsafeBitCast(setter, to: WriteBrightness.self)
        readLevel = {
            guard let display = Self.builtInDisplayID else { return nil }
            var value: Float = 0
            guard read(display, &value) == 0, value.isFinite else { return nil }
            return min(1, max(0, value))
        }
        writeLevel = { value in
            guard let display = Self.builtInDisplayID else { return false }
            return write(display, value) == 0
        }
        // Read once for the initial value. Polling would mistake automatic display
        // adjustments for user input and continuously restart the dismissal timer.
        if let value = readLevel() { level = value }
    }

    /// True when Mochi can read, and so change, the built-in display's brightness.
    var canControl: Bool { readLevel() != nil }

    /// Return false if control is unavailable so the key can continue to macOS.
    @discardableResult
    func step(up: Bool, fine: Bool) -> Bool {
        guard let current = readLevel(), current.isFinite else { return false }
        let value = Self.steppedLevel(current, up: up, fine: fine)
        guard writeLevel(value) else { return false }
        level = value
        show()
        return true
    }

    nonisolated static func steppedLevel(_ level: Float, up: Bool, fine: Bool) -> Float {
        let step: Float = fine ? 1.0 / 64 : 1.0 / 16
        let snapped = (level / step).rounded() * step
        return min(1, max(0, snapped + (up ? step : -step)))
    }

    private func show() {
        lastChangedAt = Date()
        isShowing = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(VolumeMonitor.displaySeconds))
            guard !Task.isCancelled else { return }
            self?.isShowing = false
        }
    }
}
