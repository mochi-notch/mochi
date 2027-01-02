import AppKit

/// Codex pet atlases use variable frame durations rather than Mochi's fixed-rate strips.
struct CodexPetAnimation {
    let image: NSImage
    let rows: Int
    let row: Int
    let durations: [TimeInterval]

    static func layout(task: MochiTask) -> (row: Int, durations: [TimeInterval]) {
        switch task {
        case .working: return (7, [0.12, 0.12, 0.12, 0.12, 0.12, 0.22])
        case .waiting: return (6, [0.15, 0.15, 0.15, 0.15, 0.15, 0.26])
        case .compacting: return (8, [0.15, 0.15, 0.15, 0.15, 0.15, 0.28])
        case .waving: return (3, [0.14, 0.14, 0.14, 0.28])
        case .sleeping: return (0, [1])
        case .idle: return (0, [0.28, 0.11, 0.11, 0.14, 0.14, 0.32])
        }
    }

    func frame(elapsed: TimeInterval, repeats: Bool) -> Int {
        let total = durations.reduce(0, +)
        guard elapsed.isFinite, elapsed > 0, total > 0 else { return 0 }
        if !repeats && elapsed >= total { return durations.count - 1 }
        var position = repeats ? elapsed.truncatingRemainder(dividingBy: total) : elapsed
        for (index, duration) in durations.enumerated() {
            if position < duration { return index }
            position -= duration
        }
        return durations.count - 1
    }
}

nonisolated struct CodexPetManifest: Codable {
    var id: String
    var displayName: String
    var description: String?
    var spriteVersionNumber: Int?
    var spritesheetPath: String

    var version: Int { spriteVersionNumber ?? 1 }
    var rows: Int { version == 2 ? 11 : 9 }
}

struct ImportedCodexPet: Identifiable {
    let id: String
    let name: String
    let description: String
    let folder: URL
    let manifest: CodexPetManifest
    var selectionID: String { "imported:" + id }
}

enum BuiltInCodexPet: String, CaseIterable, Identifiable {
    case terminal, rocky, clawd, orbit, ember, spark
    var id: String { rawValue }
    var selectionID: String { "builtin:" + rawValue }
    var name: String {
        switch self {
        case .terminal: "Terminal Buddy"
        case .rocky: "Rocky"
        case .clawd: "Clawd"
        case .orbit: "Orbit"
        case .ember: "Ember"
        case .spark: "Spark"
        }
    }
    var family: MochiSpriteFamily {
        switch self {
        case .terminal: .terminal
        case .rocky: .codex
        case .clawd, .ember: .claude
        case .orbit, .spark: .gemini
        }
    }

    var isEmblem: Bool { self == .ember || self == .spark }

    static func choices(for provider: AgentProvider) -> [Self] {
        switch provider {
        case .codex: [.terminal, .rocky]
        case .claude: [.clawd, .ember]
        case .gemini: [.orbit, .spark]
        case .t3: []
        }
    }
}

extension MochiSpriteFamily {
    var petProvider: AgentProvider? {
        switch self {
        case .codex: .codex
        case .claude: .claude
        case .gemini: .gemini
        case .terminal, .grok: nil
        }
    }
}
