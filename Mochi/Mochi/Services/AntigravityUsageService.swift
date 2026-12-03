import Foundation

nonisolated struct AntigravityStatus: Decodable, Sendable {
    let state: String
    let quota: [String: Bucket]?
    let observedAt: Double

    struct Bucket: Decodable, Sendable {
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?
        enum CodingKeys: String, CodingKey {
            case remainingFraction = "remaining_fraction", resetTime = "reset_time", disabled
        }
    }
}

@MainActor @Observable
final class AntigravityUsageService {
    static let shared = AntigravityUsageService()
    private(set) var periods: [String: QuotaPeriod] = [:]
    private(set) var updatedAt: Date?

    var isStale: Bool { updatedAt.map { Date().timeIntervalSince($0) > 300 } ?? true }
    var hasData: Bool { !periods.isEmpty }
    var primaryId: String? {
        periods.keys.sorted().first(where: { $0.hasPrefix("gemini") && $0.contains("weekly") })
            ?? periods.keys.sorted().first(where: { $0.hasPrefix("gemini") })
            ?? periods.keys.sorted().first
    }
    var primaryUsage: QuotaPeriod? { primaryId.flatMap { periods[$0] } }
    var primaryLabel: String { primaryId.map(Self.label) ?? "Gemini Usage" }

    static func label(_ id: String) -> String {
        id.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    func apply(_ status: AntigravityStatus) {
        guard status.observedAt.isFinite,
              updatedAt.map({ status.observedAt >= $0.timeIntervalSince1970 }) ?? true,
              let quotas = status.quota else { return }
        periods = quotas.reduce(into: [:]) { result, entry in
            let (id, bucket) = entry
            guard bucket.disabled != true, let remaining = bucket.remainingFraction,
                  remaining.isFinite, (0...1).contains(remaining) else { return }
            result[id] = QuotaPeriod(utilization: (1 - remaining) * 100, resetsAt: bucket.resetTime)
        }
        updatedAt = Date(timeIntervalSince1970: status.observedAt)
    }
}
