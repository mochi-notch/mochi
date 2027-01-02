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
        codexWeeklyUsage: QuotaPeriod?,
        geminiUsage: QuotaPeriod? = nil
    ) -> QuotaPeriod? {
        switch provider {
        case .claude: claudeUsage
        case .codex: codexSessionUsage ?? codexWeeklyUsage
        case .gemini: geminiUsage
        case .t3: nil
        }
    }

    static func collapsedRingPercentage(
        isUsageEnabled: Bool,
        provider: AgentProvider,
        claudeUsage: QuotaPeriod?,
        codexSessionUsage: QuotaPeriod?,
        codexWeeklyUsage: QuotaPeriod?,
        geminiUsage: QuotaPeriod? = nil,
        pool: UsagePool? = nil
    ) -> Int? {
        guard isUsageEnabled else { return nil }
        // T3's average across accounts, when there is one, stands for the provider.
        if let limit = pool?.mainLimit(preferring: .session) { return limit.percentUsed }
        return collapsedRingUsage(
            provider: provider,
            claudeUsage: claudeUsage,
            codexSessionUsage: codexSessionUsage,
            codexWeeklyUsage: codexWeeklyUsage,
            geminiUsage: geminiUsage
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
        codexHasUnlimitedCredits: Bool,
        geminiUsage: QuotaPeriod? = nil,
        pool: UsagePool? = nil
    ) -> CollapsedRingContent? {
        guard isUsageEnabled else { return nil }
        if let percentage = collapsedRingPercentage(
            isUsageEnabled: isUsageEnabled,
            provider: provider,
            claudeUsage: claudeUsage,
            codexSessionUsage: codexSessionUsage,
            codexWeeklyUsage: codexWeeklyUsage,
            geminiUsage: geminiUsage,
            pool: pool
        ) {
            return .percentage(percentage)
        }
        let hasCodexQuota = codexSessionUsage != nil || codexWeeklyUsage != nil
        switch provider {
        case .codex: return codexHasUnlimitedCredits && !hasCodexQuota ? .unlimited : nil
        case .claude, .gemini, .t3: return nil
        }
    }
}
