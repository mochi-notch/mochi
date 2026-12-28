import SwiftUI

struct EmotionAnalysisSettingsView: View {
    private enum TestState {
        case idle
        case testing
        case success(EmotionAnalysisTestResult)
        case failure(label: String, detail: String)
    }

    private enum CatalogState {
        case idle
        case loading
        case loaded(Int)
        case failure(String)
    }

    @State private var provider = AppSettings.emotionAnalysisProvider
    @State private var model = AppSettings.selectedEmotionAnalysisModel(for: AppSettings.emotionAnalysisProvider)
    @State private var apiKeyInput = AppSettings.apiKey(for: AppSettings.emotionAnalysisProvider) ?? ""
    /// The field's text when it was loaded (set on appear) or last saved; only an edit away from it is
    /// written back, so leaving a field a locked Keychain loaded empty can't delete the stored key.
    @State private var savedApiKeyInput = ""
    @State private var baseURLInput = AppSettings.apiBaseURL(for: AppSettings.emotionAnalysisProvider) ?? ""
    @State private var isEnabled = AppSettings.isEmotionAnalysisEnabled
    @State private var isProviderPickerExpanded = false
    @State private var isModelPickerExpanded = false
    @State private var testState: TestState = .idle
    @State private var catalogState: CatalogState = .idle
    @State private var fetchedModels: [EmotionAnalysisModel] = []
    @State private var customModelInput = ""
    @State private var setupLinkShakePhase: CGFloat = 0
    @State private var hasClaudeCodeFallback = false
    @FocusState private var isAPIKeyFocused: Bool
    @FocusState private var isBaseURLFocused: Bool
    @FocusState private var isCustomModelFocused: Bool

    private var hasApiKey: Bool {
        !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Against stock OpenAI a refresh would bury the curated picker under ~90 models.
    private var hasCustomEndpoint: Bool {
        EmotionAnalysisProvider.hasCustomEndpoint(baseURL: baseURLInput)
    }

    private var providerLabel: String {
        provider.displayName(forBaseURL: baseURLInput)
    }

    private var modelOptions: [EmotionAnalysisModel] {
        var seen = Set<EmotionAnalysisModel>()
        return (EmotionAnalysisModel.models(for: provider) + fetchedModels + [model])
            .filter { $0.provider == provider && seen.insert($0).inserted }
    }

    private var isFetchingModels: Bool {
        if case .loading = catalogState {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
                enabledSection
                providerSection
                modelSection
                apiKeySection
                baseURLSection
                testSection
                setupSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            savedApiKeyInput = apiKeyInput
            checkClaudeCodeFallback()
        }
        .onDisappear(perform: saveEdits)
        .onWindowClose(perform: saveEdits)
        .animation(MochiMotion.standard, value: isProviderPickerExpanded)
        .animation(MochiMotion.standard, value: isModelPickerExpanded)
        .onChange(of: apiKeyInput) { _, _ in
            resetTestState()
            resetCatalogState()
        }
        .onChange(of: baseURLInput) { _, _ in
            resetTestState()
            resetCatalogState()
            if !hasCustomEndpoint {
                customModelInput = ""
            }
        }
        .onChange(of: isBaseURLFocused) { _, focused in
            guard !focused else { return }
            saveBaseURL(for: provider)
        }
        .onChange(of: isAPIKeyFocused) { _, focused in
            guard focused else { return }
            withAnimation(.linear(duration: 0.28)) {
                setupLinkShakePhase += 1
            }
        }
    }

    private func checkClaudeCodeFallback() {
        if ClaudeConfigDirectoryResolver.knownResolution != nil {
            hasClaudeCodeFallback = EmotionAnalysisCredentials.shared.claudeSettingsConfig() != nil
            return
        }
        // Finding Claude's folder can mean waiting on a login shell.
        Task {
            let settingsURL = await ClaudeConfigDirectoryResolver.resolveOffMain().settingsURL
            hasClaudeCodeFallback = ClaudeSettingsConfig.load(from: settingsURL) != nil
        }
    }

    private func saveEdits() {
        saveApiKey(for: provider)
        saveBaseURL(for: provider)
    }

    private var enabledSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { isEnabled }, set: setEnabled)) {
                Text("Analyze my prompts for mood")
                    .panelFont(.body)
                    .foregroundColor(TerminalColors.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Text("When this is on, up to 2,000 characters of each prompt are sent to the provider below. With Claude, if you haven’t saved a key, Mochi uses the one from Claude Code’s settings.")
                .panelFont(.footnote)
                .foregroundColor(TerminalColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        AppSettings.setEmotionAnalysisEnabled(enabled)
        isEnabled = enabled
    }

    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerHeader(
                icon: "switch.2",
                title: "Provider",
                value: providerLabel,
                isExpanded: isProviderPickerExpanded,
                valueLineLimit: 1
            ) {
                blurAPIKeyField()
                isProviderPickerExpanded.toggle()
            }

            if isProviderPickerExpanded {
                providerPicker
            }
        }
    }

    private var providerPicker: some View {
        SettingsPicker(rowCount: EmotionAnalysisProvider.allCases.count) {
            ForEach(EmotionAnalysisProvider.allCases) { option in
                SettingsPickerOption(title: option.displayName, isSelected: provider == option) {
                    selectProvider(option)
                }
            }
        }
    }

    private var apiKeySection: some View {
        HStack {
            Image(systemName: "key")
                .panelFont(.body)
                .foregroundColor(TerminalColors.secondaryText)
                .frame(width: 20)

            Text("API Key")
                .panelFont(.body)
                .foregroundColor(TerminalColors.primaryText)
                .layoutPriority(1)

            Spacer(minLength: 12)

            apiKeyStatusView
            apiKeyField
        }
        .padding(.vertical, SettingsLayout.rowVerticalPadding)
    }

    @ViewBuilder
    private var apiKeyStatusView: some View {
        if !hasApiKey, provider == .claude, hasClaudeCodeFallback {
            statusBadge("Claude Code", color: TerminalColors.green)
        }
    }

    private var apiKeyField: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                SecureField("", text: $apiKeyInput)
                    .textFieldStyle(.plain)
                    .panelFont(.footnote, design: .monospaced)
                    .foregroundColor(TerminalColors.primaryText)
                    .padding(.horizontal, SettingsLayout.fieldHorizontalPadding)
                    .padding(.vertical, SettingsLayout.fieldVerticalPadding)
                    .background(MochiFill.tertiary)
                    .cornerRadius(6)
                    .focused($isAPIKeyFocused)
                    .onSubmit { saveApiKey(for: provider) }

                if apiKeyInput.isEmpty {
                    Text(provider.apiKeyPlaceholder)
                        .panelFont(.footnote, design: .monospaced)
                        .foregroundColor(TerminalColors.dimmedText)
                        .padding(.leading, SettingsLayout.fieldHorizontalPadding)
                        .allowsHitTesting(false)
                }
            }
            .frame(minWidth: 220, maxWidth: 300)

            Button(action: {
                blurAPIKeyField()
                saveApiKey(for: provider)
            }) {
                Image(systemName: hasApiKey ? "checkmark.circle.fill" : "arrow.right.circle")
                    .panelFont(.title)
                    .foregroundColor(hasApiKey ? TerminalColors.green : TerminalColors.dimmedText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Save API key"))
        }
    }

    private var baseURLSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "link")
                    .panelFont(.body)
                    .foregroundColor(TerminalColors.secondaryText)
                    .frame(width: 20)

                Text("Base URL")
                    .panelFont(.body)
                    .foregroundColor(TerminalColors.primaryText)
                    .layoutPriority(1)

                Spacer(minLength: 12)

                baseURLField
            }
            .padding(.vertical, SettingsLayout.rowVerticalPadding)

            // Such an address worked before, so say why it stopped.
            if EmotionAnalysisProvider.baseURLError(for: baseURLInput) == .insecureBaseURL {
                testDetailText(EmotionAnalysisRequestError.insecureBaseURL.localizedDescription, lineLimit: 3, color: TerminalColors.red)
            }
        }
    }

    private var baseURLField: some View {
        ZStack(alignment: .leading) {
            TextField("", text: $baseURLInput)
                .textFieldStyle(.plain)
                .panelFont(.footnote, design: .monospaced)
                .foregroundColor(TerminalColors.primaryText)
                .padding(.horizontal, SettingsLayout.fieldHorizontalPadding)
                .padding(.vertical, SettingsLayout.fieldVerticalPadding)
                .background(MochiFill.tertiary)
                .cornerRadius(6)
                .focused($isBaseURLFocused)
                .onSubmit { saveBaseURL(for: provider) }

            if baseURLInput.isEmpty {
                Text(provider.apiBaseURLPlaceholder)
                    .panelFont(.footnote, design: .monospaced)
                    .foregroundColor(TerminalColors.dimmedText)
                    .padding(.leading, SettingsLayout.fieldHorizontalPadding)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 220, maxWidth: 300)
    }

    private var setupSection: some View {
        Button(action: openAPIKeyPage) {
            SettingsRowView(icon: "arrow.up.right.square", title: "Get API Key") {
                Image(systemName: "arrow.up.right")
                    .panelFont(.caption)
                    .foregroundColor(TerminalColors.dimmedText)
            }
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isAPIKeyFocused ? TerminalColors.hoverBackground : Color.clear)
                    .padding(.horizontal, -4)
                    .padding(.vertical, -2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isAPIKeyFocused ? MochiFill.separator : Color.clear, lineWidth: 1)
                    .padding(.horizontal, -4)
                    .padding(.vertical, -2)
            )
        }
        .buttonStyle(.plain)
        .modifier(HorizontalShake(animatableData: setupLinkShakePhase))
        .animation(MochiMotion.quick, value: isAPIKeyFocused)
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: testEmotionAnalysis) {
                SettingsRowView(icon: "bolt.horizontal", title: "Test") {
                    testStatusView
                }
            }
            .buttonStyle(.plain)
            .disabled(isTesting || !canTest)

            testDetailView
        }
    }

    @ViewBuilder
    private var testStatusView: some View {
        switch testState {
        case .idle:
            if canTest {
                Image(systemName: "play.circle")
                    .panelFont(.headline)
                    .foregroundColor(TerminalColors.dimmedText)
            } else {
                statusBadge(String(localized: "Missing key"), color: TerminalColors.red)
            }
        case .testing:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 16, height: 16)
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .panelFont(.headline)
                .foregroundColor(TerminalColors.green)
        case .failure(let label, _):
            statusBadge(label, color: TerminalColors.red)
        }
    }

    @ViewBuilder
    private var testDetailView: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .testing:
            testDetailText(String(localized: "Testing \(providerLabel) with \(model.displayName)..."))
        case .success(let result):
            testDetailText(String(localized: "Result: \(testResultText(result))"))
        case .failure(_, let detail):
            testDetailText(detail, lineLimit: 3)
        }
    }

    private func testDetailText(_ text: String, lineLimit: Int = 1, color: Color = TerminalColors.dimmedText) -> some View {
        Text(text)
            .panelFont(.caption)
            .foregroundColor(color)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 28)
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SettingsPickerHeader(
                    icon: "cpu",
                    title: "Model",
                    value: model.displayName,
                    isExpanded: isModelPickerExpanded,
                    valueLineLimit: 1,
                    valueTruncationMode: .middle
                ) {
                    blurAPIKeyField()
                    isModelPickerExpanded.toggle()
                }

                if hasCustomEndpoint {
                    refreshModelsButton
                }
            }

            if isModelPickerExpanded {
                modelPicker
            }

            catalogDetailView
        }
    }

    private var refreshModelsButton: some View {
        Button(action: refreshModelCatalog) {
            Group {
                if isFetchingModels {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .panelFont(.footnote)
                        .foregroundColor(hasApiKey ? TerminalColors.secondaryText : TerminalColors.dimmedText)
                }
            }
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFetchingModels || !hasApiKey)
        .help("Fetch the models this endpoint serves")
        .accessibilityLabel(Text("Fetch the models this endpoint serves"))
    }

    @ViewBuilder
    private var catalogDetailView: some View {
        switch catalogState {
        case .idle, .loading:
            EmptyView()
        case .loaded(let count):
            testDetailText(String(localized: "Found \(count) models at this endpoint."))
        case .failure(let message):
            testDetailText(String(localized: "Could not list models: \(message)"), lineLimit: 3)
        }
    }

    private var modelPicker: some View {
        SettingsPicker(rowCount: modelOptions.count + (hasCustomEndpoint ? 1 : 0)) {
            ForEach(modelOptions) { option in
                SettingsPickerOption(title: option.displayName, isSelected: model == option) {
                    selectModel(option)
                }
            }
            if hasCustomEndpoint {
                customModelRow
            }
        }
    }

    private var customModelRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.clear)
                .frame(width: 6, height: 6)

            ZStack(alignment: .leading) {
                TextField("", text: $customModelInput)
                    .textFieldStyle(.plain)
                    .panelFont(.footnote, design: .monospaced)
                    .foregroundColor(TerminalColors.primaryText)
                    .focused($isCustomModelFocused)
                    .onSubmit(commitCustomModel)

                if customModelInput.isEmpty {
                    Text("Custom model id")
                        .panelFont(.footnote, design: .monospaced)
                        .foregroundColor(TerminalColors.dimmedText)
                        .allowsHitTesting(false)
                }
            }

            Button(action: commitCustomModel) {
                Image(systemName: "arrow.right.circle")
                    .panelFont(.body)
                    .foregroundColor(hasCustomModelInput ? TerminalColors.green : TerminalColors.dimmedText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Use custom model"))
            .disabled(!hasCustomModelInput)
        }
        .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
        .padding(.vertical, SettingsLayout.pickerOptionVerticalPadding)
    }

    private var hasCustomModelInput: Bool {
        !customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canTest: Bool {
        hasApiKey || (provider == .claude && hasClaudeCodeFallback)
    }

    private var isTesting: Bool {
        if case .testing = testState {
            return true
        }
        return false
    }

    private func selectProvider(_ newProvider: EmotionAnalysisProvider) {
        blurAPIKeyField()
        guard newProvider != provider else { return }
        saveApiKey(for: provider)
        saveBaseURL(for: provider)
        AppSettings.keepEmotionAnalysisOffIfUnset(isShownOn: isEnabled)
        provider = newProvider
        AppSettings.emotionAnalysisProvider = newProvider
        model = AppSettings.selectedEmotionAnalysisModel(for: newProvider)
        apiKeyInput = AppSettings.apiKey(for: newProvider) ?? ""
        savedApiKeyInput = apiKeyInput
        baseURLInput = AppSettings.apiBaseURL(for: newProvider) ?? ""
        isEnabled = AppSettings.isEmotionAnalysisEnabled
        customModelInput = ""
        resetTestState()
        resetCatalogState()
    }

    private func selectModel(_ newModel: EmotionAnalysisModel) {
        blurAPIKeyField()
        isCustomModelFocused = false
        guard newModel != model else { return }
        model = newModel
        AppSettings.setEmotionAnalysisModel(newModel, for: provider)
        resetTestState()
    }

    private func commitCustomModel() {
        let trimmed = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selectModel(EmotionAnalysisModel.resolve(trimmed, for: provider))
        customModelInput = ""
        isCustomModelFocused = false
    }

    private func refreshModelCatalog() {
        blurAPIKeyField()
        guard !isFetchingModels else { return }
        // Deliberately does not persist the base URL: a refresh could then clear a stored one.
        catalogState = .loading

        let currentProvider = provider
        let currentAPIKey = apiKeyInput
        let currentBaseURL = baseURLInput

        Task { @MainActor in
            do {
                let models = try await ModelCatalogService.shared.fetchModels(
                    provider: currentProvider,
                    apiKey: currentAPIKey,
                    baseURL: currentBaseURL
                )
                guard isCurrentCatalogSnapshot(provider: currentProvider, apiKey: currentAPIKey, baseURL: currentBaseURL) else { return }
                fetchedModels = models
                catalogState = .loaded(models.count)
                isModelPickerExpanded = true
            } catch {
                guard isCurrentCatalogSnapshot(provider: currentProvider, apiKey: currentAPIKey, baseURL: currentBaseURL) else { return }
                catalogState = .failure(errorDetailText(error, fallback: testErrorText(error)))
            }
        }
    }

    private func resetCatalogState() {
        catalogState = .idle
        fetchedModels = []
    }

    private func isCurrentCatalogSnapshot(
        provider: EmotionAnalysisProvider,
        apiKey: String,
        baseURL: String
    ) -> Bool {
        self.provider == provider && apiKeyInput == apiKey && baseURLInput == baseURL
    }

    static func isApiKeyEdited(input: String, loaded: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines) != loaded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveApiKey(for provider: EmotionAnalysisProvider) {
        guard Self.isApiKeyEdited(input: apiKeyInput, loaded: savedApiKeyInput) else { return }
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        AppSettings.keepEmotionAnalysisOffIfUnset(isShownOn: isEnabled)
        // A failed write stays an edit, so the next save tries again.
        if AppSettings.setApiKey(trimmed.isEmpty ? nil : trimmed, for: provider) {
            savedApiKeyInput = trimmed
        }
        isEnabled = AppSettings.isEmotionAnalysisEnabled
    }

    private func saveBaseURL(for provider: EmotionAnalysisProvider) {
        AppSettings.setApiBaseURL(baseURLInput, for: provider)
    }

    private func openAPIKeyPage() {
        blurAPIKeyField()
        NSWorkspace.shared.open(provider.apiKeyURL)
    }

    private func testEmotionAnalysis() {
        blurAPIKeyField()
        guard !isTesting else { return }
        testState = .testing

        let currentProvider = provider
        let currentModel = model
        let currentAPIKey = apiKeyInput
        let currentBaseURL = baseURLInput

        Task { @MainActor in
            do {
                let result = try await EmotionAnalyzer.shared.testConfiguration(
                    provider: currentProvider,
                    model: currentModel,
                    apiKey: currentAPIKey,
                    baseURL: currentBaseURL
                )
                guard isCurrentTestSnapshot(provider: currentProvider, model: currentModel, apiKey: currentAPIKey, baseURL: currentBaseURL) else { return }
                testState = .success(result)
            } catch {
                guard isCurrentTestSnapshot(provider: currentProvider, model: currentModel, apiKey: currentAPIKey, baseURL: currentBaseURL) else { return }
                testState = .failure(
                    label: testErrorText(error),
                    detail: canTest
                        ? errorDetailText(error, fallback: String(localized: "Could not verify this configuration."))
                        : String(localized: "Add an API key to test this configuration.")
                )
            }
        }
    }

    private func resetTestState() {
        testState = .idle
    }

    private func isCurrentTestSnapshot(
        provider: EmotionAnalysisProvider,
        model: EmotionAnalysisModel,
        apiKey: String,
        baseURL: String
    ) -> Bool {
        self.provider == provider && self.model == model && apiKeyInput == apiKey && baseURLInput == baseURL
    }

    private func blurAPIKeyField() {
        isAPIKeyFocused = false
    }

    private static let intensityFractionDigits = 2

    private func testResultText(_ result: EmotionAnalysisTestResult) -> String {
        let emotion = MochiEmotion(rawValue: result.emotion.lowercased())?.displayName ?? result.emotion.capitalized
        let intensity = result.intensity.formatted(.number.precision(.fractionLength(Self.intensityFractionDigits)))
        return "\(emotion) \(intensity) - \(result.latencyMilliseconds)ms"
    }

    /// The badge stays terse; the line under it carries whatever the endpoint actually said, which
    /// is the only way to tell a model or base-URL mismatch apart from a plain bad key.
    private func errorDetailText(_ error: Error, fallback: String) -> String {
        guard let requestError = error as? EmotionAnalysisRequestError,
              let description = requestError.errorDescription else {
            return fallback
        }
        return description
    }

    private func testErrorText(_ error: Error) -> String {
        if let requestError = error as? EmotionAnalysisRequestError {
            return requestError.shortLabel
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return String(localized: "Offline")
            case .timedOut:
                return String(localized: "Timeout")
            default:
                return String(localized: "Failed")
            }
        }

        return String(localized: "Failed")
    }

    private func statusBadge(_ text: String, color: Color) -> some View {
        SettingsStatusBadge(text: text, color: color)
    }
}

private struct HorizontalShake: GeometryEffect {
    var travelDistance: CGFloat = 3
    var cyclesPerUnit: CGFloat = 1
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: travelDistance * sin(animatableData * .pi * 2 * cyclesPerUnit),
                y: 0
            )
        )
    }
}
