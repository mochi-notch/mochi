import Foundation

nonisolated struct ProviderConfig: Sendable {
    let fallbackResource: String
    let modelsDevKey: ModelsDevKey?
    let plausibilityAnchors: [String]
    let normalize: @Sendable (String) -> String
    let snapshotFileName: String
    var pricesUnlistedVariantsByPrefix = false

    enum ModelsDevKey: Sendable { case anthropic, openai, google }

    static let claude = ProviderConfig(
        fallbackResource: "claude-pricing-fallback",
        modelsDevKey: .anthropic,
        plausibilityAnchors: ["claude-sonnet-4", "claude-opus-4"],
        normalize: CostPricing.normalizeClaudeModel,
        snapshotFileName: "models-dev.json")

    static let codex = ProviderConfig(
        fallbackResource: "codex-pricing-fallback",
        modelsDevKey: .openai,
        plausibilityAnchors: ["gpt-5"],
        normalize: CostPricing.normalizeOpenAIModel,
        snapshotFileName: "models-dev-openai.json")

    static let gemini = ProviderConfig(
        fallbackResource: "gemini-pricing-fallback",
        modelsDevKey: .google,
        plausibilityAnchors: ["gemini-3"],
        normalize: CostPricing.normalizeGeminiModel,
        snapshotFileName: "models-dev-google.json")

}

nonisolated final class PricingCatalog: ClaudePricingProviding, @unchecked Sendable {
    private struct Snapshot: Codable {
        let version: Int
        let models: [String: ClaudeModelPricing]
    }

    private let lock = NSLock()
    private let refreshLock = NSLock()
    private var table: [String: ClaudeModelPricing]
    private let snapshotURL: URL?
    private let config: ProviderConfig
    private let source: ModelsDevPricingSource

    init(config: ProviderConfig = .claude, fallbackBundle: Bundle, snapshotURL: URL? = nil,
         source: ModelsDevPricingSource = .shared) {
        self.config = config
        self.source = source
        table = Self.loadFallback(bundle: fallbackBundle, config: config)
        if let url = snapshotURL, let overlay = Self.loadSnapshot(url: url) {
            table.merge(overlay) { _, new in new }
        }
        self.snapshotURL = snapshotURL
    }

    convenience init(config: ProviderConfig = .claude, fallbackBundle: Bundle, snapshotURL: URL? = nil,
                     fetchCatalog: @escaping @Sendable () async -> Data?) {
        self.init(config: config, fallbackBundle: fallbackBundle, snapshotURL: snapshotURL,
                  source: ModelsDevPricingSource(fetchCatalog: fetchCatalog))
    }

    init(table: [String: ClaudeModelPricing]) {
        self.config = .claude
        self.source = ModelsDevPricingSource(fetchCatalog: { nil })
        self.table = table
        self.snapshotURL = nil
    }

    private static func loadFallback(bundle: Bundle, config: ProviderConfig) -> [String: ClaudeModelPricing] {
        guard let url = bundle.url(forResource: config.fallbackResource, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return [:] }
        return snap.models
    }

    private static func loadSnapshot(url: URL) -> [String: ClaudeModelPricing]? {
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return nil }
        return snap.models
    }

    static func defaultSnapshotURL(for config: ProviderConfig) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CostUsage/\(config.snapshotFileName)")
    }

    var canRefreshFromNetwork: Bool {
        config.modelsDevKey != nil
    }

    func pricing(model: String) -> ClaudeModelPricing? {
        let key = config.normalize(model)
        lock.lock(); defer { lock.unlock() }
        if let exact = table[key] {
            return exact
        }
        guard config.pricesUnlistedVariantsByPrefix else { return nil }
        return table
            .filter { key.hasPrefix($0.key + "-") }
            .max { $0.key.count < $1.key.count }?
            .value
    }

    enum RefreshResult: Equatable {
        case failed, unchanged, changed
    }

    @discardableResult
    @concurrent func refreshFromNetwork() async -> RefreshResult {
        guard config.modelsDevKey != nil, let decoded = await source.request().value else { return .failed }
        return apply(decoded)
    }

    @discardableResult
    func processNetworkData(_ data: Data) -> Bool {
        guard let decoded = ModelsDev.decode(data) else { return false }
        return apply(decoded) != .failed
    }

    private func apply(_ decoded: ModelsDev) -> RefreshResult {
        let provider: ModelsDev.Provider?
        switch config.modelsDevKey {
        case .anthropic: provider = decoded.anthropic
        case .openai: provider = decoded.openai
        case .google: provider = decoded.google
        case nil: provider = nil
        }
        guard let provider else { return .failed }

        let perMillion = 1_000_000.0
        var updated: [String: ClaudeModelPricing] = [:]

        for (rawId, lenient) in provider.models {
            guard let cost = lenient.entry?.cost else { continue }
            let key = config.normalize(rawId)

            let firstTier = cost.tiers?.first(where: { $0.tier?.type == "context" })
            let thresholdTokens = firstTier?.tier?.size

            // Without its own price, cached input costs the same as other input, as for the GPT pro models.
            updated[key] = ClaudeModelPricing(
                inputPerToken: cost.input / perMillion,
                outputPerToken: cost.output / perMillion,
                cacheCreationPerToken: (cost.cache_write ?? 0) / perMillion,
                cacheReadPerToken: (cost.cache_read ?? cost.input) / perMillion,
                cacheCreation1hPerToken: nil,
                thresholdTokens: thresholdTokens,
                inputPerTokenAboveThreshold: firstTier.map { $0.input / perMillion },
                outputPerTokenAboveThreshold: firstTier.map { $0.output / perMillion },
                cacheCreationPerTokenAboveThreshold: firstTier.map { ($0.cache_write ?? 0) / perMillion },
                cacheReadPerTokenAboveThreshold: firstTier.map { ($0.cache_read ?? $0.input) / perMillion })
        }

        guard Self.isPlausibleRefresh(updated, anchors: config.plausibilityAnchors) else { return .failed }

        refreshLock.lock(); defer { refreshLock.unlock() }
        let changedTable: [String: ClaudeModelPricing]? = lock.withLock {
            guard updated.contains(where: { table[$0.key] != $0.value }) else { return nil }
            table.merge(updated) { _, new in new }
            return table
        }
        guard let changedTable else { return .unchanged }
        persistSnapshot(changedTable)
        return .changed
    }

    private func persistSnapshot(_ updated: [String: ClaudeModelPricing]) {
        guard let url = snapshotURL,
              let data = try? JSONEncoder().encode(Snapshot(version: 1, models: updated)) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func signature() -> String {
        lock.lock()
        let sorted = table.sorted(by: { $0.key < $1.key })
        lock.unlock()

        let fmt: (Double) -> String = { String(format: "%.12g", $0) }
        let fmtOpt: (Double?) -> String = { $0.map { String(format: "%.12g", $0) } ?? "-" }
        var buffer = ""
        for (key, p) in sorted {
            buffer += "\(key):\(fmt(p.inputPerToken)):\(fmt(p.outputPerToken)):\(fmt(p.cacheCreationPerToken)):\(fmt(p.cacheReadPerToken)):\(p.thresholdTokens ?? -1):\(fmtOpt(p.inputPerTokenAboveThreshold)):\(fmtOpt(p.outputPerTokenAboveThreshold)):\(fmtOpt(p.cacheCreationPerTokenAboveThreshold)):\(fmtOpt(p.cacheReadPerTokenAboveThreshold))"
            // Added only when set, so caches signed before this price was covered still match.
            if let oneHourCacheWrite = p.cacheCreation1hPerToken {
                buffer += ":1h=\(fmt(oneHourCacheWrite))"
            }
        }
        let fnvOffsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
        let fnvPrime: UInt64 = 0x0000_0100_0000_01b3
        var hash = fnvOffsetBasis
        for byte in buffer.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* fnvPrime
        }
        return String(hash, radix: 16)
    }

    static func isPlausibleRefresh(_ candidate: [String: ClaudeModelPricing], anchors: [String]) -> Bool {
        anchors.allSatisfy { anchor in candidate.keys.contains(where: { $0.hasPrefix(anchor) }) }
    }
}

/// The decoded response lives only as long as the callers sharing this fetch.
actor ModelsDevPricingSource {
    static let shared = ModelsDevPricingSource {
        let url = URL(string: "https://models.dev/api.json")!
        return try? await URLSession.shared.data(from: url).0
    }

    private let fetchCatalog: @Sendable () async -> Data?
    private var inFlight: Task<ModelsDev?, Never>?

    init(fetchCatalog: @escaping @Sendable () async -> Data?) {
        self.fetchCatalog = fetchCatalog
    }

    func request() -> Task<ModelsDev?, Never> {
        if let inFlight { return inFlight }
        let task = Task {
            defer { inFlight = nil }
            return await Self.fetchAndDecode(fetchCatalog)
        }
        inFlight = task
        return task
    }

    @concurrent private static func fetchAndDecode(_ fetch: @Sendable () async -> Data?) async -> ModelsDev? {
        guard let data = await fetch() else { return nil }
        return ModelsDev.decode(data)
    }
}

nonisolated struct ModelsDev: Decodable, Sendable {
    let anthropic: ModelsDev.Provider?
    let openai: ModelsDev.Provider?
    let google: ModelsDev.Provider?

    struct Provider: Decodable, Sendable {
        let models: [String: ModelsDev.LenientEntry]
    }

    struct LenientEntry: Decodable, Sendable {
        let entry: ModelEntry?

        init(from decoder: any Decoder) {
            entry = try? ModelEntry(from: decoder)
        }
    }

    struct ModelEntry: Decodable, Sendable {
        let cost: ModelsDev.Cost?
    }

    struct Cost: Decodable, Sendable {
        let input: Double
        let output: Double
        let cache_read: Double?
        let cache_write: Double?
        let tiers: [ModelsDev.Tier]?
    }

    struct Tier: Decodable, Sendable {
        let input: Double
        let output: Double
        let cache_read: Double?
        let cache_write: Double?
        let tier: ModelsDev.TierSpec?
    }

    struct TierSpec: Decodable, Sendable {
        let type: String
        let size: Int
    }
}

extension ModelsDev {
    nonisolated static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        return try? decoder.decode(Self.self, from: ModelsDevSections.select(from: data) ?? data)
    }
}

/// Keeps Foundation's JSON index small by copying only the three top-level entries we use.
nonisolated private struct ModelsDevSections {
    private let bytes: UnsafeBufferPointer<UInt8>
    private var index = 0

    static func select(from data: Data) -> Data? {
        data.withUnsafeBytes { rawBytes in
            var scanner = Self(bytes: rawBytes.bindMemory(to: UInt8.self))
            return scanner.select()
        }
    }

    private mutating func select() -> Data? {
        guard take(0x7B) else { return nil } // {
        var result = Data([0x7B])
        var selected = Set<String>()
        if !take(0x7D) { // }
            repeat {
                whitespace()
                let start = index
                guard string() else { return nil }
                let keyBytes = bytes[(start + 1)..<(index - 1)]
                // Escaped top-level names need Foundation's key semantics.
                guard !keyBytes.contains(0x5C), let key = String(bytes: keyBytes, encoding: .utf8),
                      take(0x3A), value(depth: 0) else { return nil } // :
                if key == "anthropic" || key == "openai" || key == "google" {
                    guard selected.insert(key).inserted else { return nil }
                    if selected.count > 1 { result.append(0x2C) } // ,
                    result.append(contentsOf: bytes[start..<index])
                }
            } while take(0x2C)
            guard take(0x7D) else { return nil }
        }
        whitespace()
        guard index == bytes.count else { return nil }
        result.append(0x7D)
        return result
    }

    private mutating func whitespace() {
        while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
            index += 1
        }
    }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func take(_ byte: UInt8) -> Bool {
        whitespace()
        return consume(byte)
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        index += 1
        return true
    }

    private mutating func value(depth: Int) -> Bool {
        guard depth < 64 else { return false }
        whitespace()
        switch current {
        case 0x22: return string() // "
        case 0x7B, 0x5B: // { [
            let object = current == 0x7B
            let end: UInt8 = object ? 0x7D : 0x5D
            index += 1
            if take(end) { return true }
            repeat {
                whitespace()
                if object, !(string() && take(0x3A)) { return false }
                guard value(depth: depth + 1) else { return false }
            } while take(0x2C)
            return take(end)
        case 0x74: return literal("true")
        case 0x66: return literal("false")
        case 0x6E: return literal("null")
        default: return number()
        }
    }

    private mutating func string() -> Bool {
        guard consume(0x22) else { return false }
        let start = index
        var ascii = true
        while let byte = current {
            index += 1
            if byte == 0x22 {
                return ascii || String(bytes: bytes[start..<(index - 1)], encoding: .utf8) != nil
            }
            if byte >= 0x80 { ascii = false }
            if byte < 0x20 { return false }
            if byte == 0x5C {
                guard let escape = current else { return false }
                index += 1
                switch escape {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74: break
                case 0x75: // u
                    for _ in 0..<4 {
                        guard let hex = current,
                              (0x30...0x39).contains(hex) || (0x41...0x46).contains(hex)
                                || (0x61...0x66).contains(hex) else { return false }
                        index += 1
                    }
                default: return false
                }
            }
        }
        return false
    }

    private mutating func literal(_ literal: StaticString) -> Bool {
        literal.withUTF8Buffer { $0.allSatisfy { consume($0) } }
    }

    private mutating func digits() -> Bool {
        let start = index
        while let byte = current, (0x30...0x39).contains(byte) { index += 1 }
        return start != index
    }

    private mutating func number() -> Bool {
        _ = consume(0x2D) // -
        guard consume(0x30) || digits() else { return false }
        if consume(0x2E), !digits() { return false } // .
        if consume(0x65) || consume(0x45) { // e E
            _ = consume(0x2B) || consume(0x2D)
            return digits()
        }
        return true
    }
}
