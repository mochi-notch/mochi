import Foundation

/// Things that can take over the closed notch, most important first.
nonisolated enum LiveActivity: Int, CaseIterable, Comparable {
    /// Claude or Codex is waiting for your answer. Stays until you answer.
    case approval
    /// The volume just changed. Shows for a moment, then hands back.
    case volume
    /// A usage window passed 80% or 95%, or today's spend passed the budget. Shows for a moment.
    case budget
    /// The charger was connected or removed, or the battery is low or full. Shows for a moment.
    case battery
    /// A timer is counting down (or just finished).
    case timer
    /// An agent is working: the mascot and usage ring, as before.
    case agent
    /// Music is playing: the waveform.
    case music

    static func < (lhs: LiveActivity, rhs: LiveActivity) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Everything active right now, highest priority first. The first one gets the notch.
    static func ranked(
        needsApproval: Bool,
        volumeShowing: Bool,
        budgetShowing: Bool = false,
        batteryShowing: Bool = false,
        timerVisible: Bool,
        agentWorking: Bool,
        musicPlaying: Bool
    ) -> [LiveActivity] {
        var active: [LiveActivity] = []
        if needsApproval { active.append(.approval) }
        if volumeShowing { active.append(.volume) }
        if budgetShowing { active.append(.budget) }
        if batteryShowing { active.append(.battery) }
        if timerVisible { active.append(.timer) }
        if agentWorking { active.append(.agent) }
        if musicPlaying { active.append(.music) }
        return active.sorted()
    }
}
