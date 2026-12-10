import Foundation

/// A change in the battery worth a moment in the closed notch.
nonisolated enum BatteryEvent: Equatable, Sendable {
    /// The power adapter was just connected.
    case pluggedIn
    /// The power adapter was just disconnected.
    case unplugged
    /// The charge just fell to this threshold while on battery.
    case low(Int)
    /// The battery just reached 100% while plugged in.
    case charged

    /// Charge levels that earn a warning on the way down, highest first.
    static let lowThresholds = [20, 10]

    /// What, if anything, changed between two readings. The first reading after launch and
    /// Macs without a battery show nothing; ordinary one-percent ticks show nothing either.
    static func event(from old: BatteryMonitor.Reading?, to new: BatteryMonitor.Reading?) -> BatteryEvent? {
        guard let old, let new else { return nil }
        if !old.isPluggedIn && new.isPluggedIn { return .pluggedIn }
        if old.isPluggedIn && !new.isPluggedIn { return .unplugged }
        if !new.isPluggedIn,
           let crossed = lowThresholds.last(where: { old.percent > $0 && new.percent <= $0 }) {
            return .low(crossed)
        }
        if new.isPluggedIn && old.percent < 100 && new.percent >= 100 { return .charged }
        return nil
    }

    var isWarning: Bool {
        if case .low = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .pluggedIn: String(localized: "Charging")
        case .unplugged: String(localized: "On Battery")
        case .low: String(localized: "Low Battery")
        case .charged: String(localized: "Fully Charged")
        }
    }
}
