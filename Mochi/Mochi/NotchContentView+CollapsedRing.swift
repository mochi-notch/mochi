extension NotchContentView {
    static func collapsedRingProvider(
        spriteSession: SessionData?,
        effectiveSession: SessionData?,
        lastUsedProvider: AgentProvider
    ) -> AgentProvider {
        (spriteSession ?? effectiveSession)?.provider ?? lastUsedProvider
    }

    static func collapsedRingUsage(
        provider: AgentProvider,
        claudeUsage: QuotaPeriod?,
        codexSessionUsage: QuotaPeriod?,
        codexWeeklyUsage: QuotaPeriod?
    ) -> QuotaPeriod? {
        switch provider {
        case .claude: claudeUsage
        case .codex: codexSessionUsage ?? codexWeeklyUsage
        case .gemini: nil
        }
    }

    static func collapsedRingPercentage(
        isUsageEnabled: Bool,
        provider: AgentProvider,
        claudeUsage: QuotaPeriod?,
        codexSessionUsage: QuotaPeriod?,
        codexWeeklyUsage: QuotaPeriod?
    ) -> Int? {
        guard isUsageEnabled else { return nil }
        return collapsedRingUsage(
            provider: provider,
            claudeUsage: claudeUsage,
            codexSessionUsage: codexSessionUsage,
            codexWeeklyUsage: codexWeeklyUsage
        )?.usagePercentage
    }

    enum CollapsedRingContent: Equatable {
        case percentage(Int)
        case unlimited
    }

    static func collapsedRingContent(
        isUsageEnabled: Bool,
        provider: AgentProvider,
        claudeUsage: QuotaPeriod?,
        codexSessionUsage: QuotaPeriod?,
        codexWeeklyUsage: QuotaPeriod?,
        codexHasUnlimitedCredits: Bool
    ) -> CollapsedRingContent? {
        guard isUsageEnabled else { return nil }
        if let percentage = collapsedRingPercentage(
            isUsageEnabled: isUsageEnabled,
            provider: provider,
            claudeUsage: claudeUsage,
            codexSessionUsage: codexSessionUsage,
            codexWeeklyUsage: codexWeeklyUsage
        ) {
            return .percentage(percentage)
        }
        let hasCodexQuota = codexSessionUsage != nil || codexWeeklyUsage != nil
        switch provider {
        case .codex: return codexHasUnlimitedCredits && !hasCodexQuota ? .unlimited : nil
        case .claude, .gemini: return nil
        }
    }
}
