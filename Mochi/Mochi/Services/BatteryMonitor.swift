import Combine
import Foundation
import IOKit.ps

/// Reads the built-in battery from macOS's power-source info. Entirely local:
/// macOS calls back whenever the charge or the power adapter changes.
@MainActor
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    struct Reading: Equatable {
        var percent: Int
        var isCharging: Bool
        var isPluggedIn: Bool
        var minutesToFull: Int?
    }

    /// Nil on Macs without a battery.
    @Published private(set) var reading: Reading?
    private var runLoopSource: CFRunLoopSource?

    func start() {
        guard runLoopSource == nil else { return }
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            // Delivered on the main run loop, where the source is installed.
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        runLoopSource = source
    }

    func refresh() {
        let latest = Self.read()
        if latest != reading { reading = latest }
    }

    nonisolated static func read() -> Reading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0 else { continue }
            let minutesToFull = (description[kIOPSTimeToFullChargeKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            return Reading(
                percent: Int((Double(current) / Double(maximum) * 100).rounded()),
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                isPluggedIn: (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                minutesToFull: minutesToFull
            )
        }
        return nil
    }
}
