import SwiftUI
import AIAssistant
import TableForgeCore

struct AIAssistantPanel: View {
    @Environment(AppState.self) private var appState

    let currentSQL: String
    let lastError: String?
    let onInsertSQL: (String) -> Void
    let onRunSQL: (String) -> Void

    @State private var promptText: String = ""
    @State private var generatedOutput: String = ""
    @State private var isGenerating: Bool = false
    @State private var errorMessage: String?
    @State private var showSettingsSheet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Schema-Aware AI", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach(appState.aiConfig.profiles) { profile in
                        Button {
                            Task { await appState.selectAIModelProfile(profile.id) }
                        } label: {
                            HStack {
                                Text(profile.name)
                                if profile.id == appState.aiConfig.activeProfile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Configure Custom Models...") {
                        showSettingsSheet = true
                    }
                } label: {
                    Text(appState.aiConfig.activeProfile.model)
                        .font(.caption2)
                }
                .menuStyle(.borderlessButton)

                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Configure AI Models")
            }

            Text("Only table & column metadata is sent (\(appState.cachedColumnsByTable.count) tables cached). Row data stays local.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            TextField("Ask in natural language (e.g., Top 5 salaries by department)...", text: $promptText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)

            HStack(spacing: 8) {
                Button {
                    Task { await runNL2SQL() }
                } label: {
                    if isGenerating {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Generate SQL", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGenerating || promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let lastError, !lastError.isEmpty {
                    Button {
                        Task { await runDiagnose(errorOrPlan: lastError) }
                    } label: {
                        Label("Explain Error", systemImage: "stethoscope")
                    }
                    .disabled(isGenerating)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !generatedOutput.isEmpty {
                Divider()
                ScrollView {
                    Text(generatedOutput)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack {
                    Button("Insert into Editor") {
                        onInsertSQL(SchemaPromptBuilder.extractSQL(from: generatedOutput))
                    }
                    Button("Insert & Run") {
                        let sql = SchemaPromptBuilder.extractSQL(from: generatedOutput)
                        onInsertSQL(sql)
                        onRunSQL(sql)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Spacer()
        }
        .padding(12)
        .frame(width: 310)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showSettingsSheet) {
            AISettingsSheet()
        }
    }

    private func runNL2SQL() async {
        isGenerating = true
        errorMessage = nil
        defer { isGenerating = false }

        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: appState.activeProfile?.kind ?? .sqlite,
            databaseName: appState.activeProfile?.databaseName,
            columnsByTable: appState.cachedColumnsByTable
        )

        do {
            generatedOutput = try await appState.aiService.generateSQL(
                question: promptText,
                schemaContext: context,
                config: appState.aiConfig,
                apiKey: appState.loadAIApiKey()
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runDiagnose(errorOrPlan: String) async {
        isGenerating = true
        errorMessage = nil
        defer { isGenerating = false }

        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: appState.activeProfile?.kind ?? .sqlite,
            databaseName: appState.activeProfile?.databaseName,
            columnsByTable: appState.cachedColumnsByTable
        )

        do {
            generatedOutput = try await appState.aiService.diagnoseQuery(
                sql: currentSQL,
                errorOrPlan: errorOrPlan,
                schemaContext: context,
                config: appState.aiConfig,
                apiKey: appState.loadAIApiKey()
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct AISettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProfileID: UUID = UUID()
    @State private var displayName: String = ""
    @State private var preset: AIProviderPreset = .ollama
    @State private var protocolKind: AIProtocolKind = .openAIChatCompletions
    @State private var endpointURL: String = ""
    @State private var model: String = ""
    @State private var apiKey: String = ""
    @State private var temperature: Double = 0.1
    @State private var maxSteps: Int = 8
    @State private var supportsNativeTools: Bool = true
    @State private var customHeadersText: String = ""

    @State private var fetchedModels: [String] = []
    @State private var isFetchingModels: Bool = false
    @State private var isTesting: Bool = false
    @State private var statusFeedback: (isError: Bool, message: String)?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("AI Models & Custom Endpoints", systemImage: "cpu")
                    .font(.headline)
                Spacer()
                Button("Close") { dismiss() }
            }
            .padding()

            Divider()

            HSplitView {
                // Left: Saved Custom Model Profiles
                VStack(spacing: 0) {
                    List(appState.aiConfig.profiles, selection: Binding(
                        get: { Optional(selectedProfileID) },
                        set: { if let id = $0 { loadProfileIntoEditor(id: id) } }
                    )) { prof in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(prof.name)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                if prof.id == appState.aiConfig.activeProfile.id {
                                    Spacer()
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            Text("\(prof.model) · \(prof.preset.rawValue)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .tag(prof.id)
                    }
                    .listStyle(.sidebar)

                    Divider()

                    HStack(spacing: 8) {
                        Button {
                            createNewCustomProfile()
                        } label: {
                            Label("Add Custom", systemImage: "plus")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)

                        Spacer()

                        Button {
                            Task {
                                await appState.deleteAIModelProfile(selectedProfileID)
                                loadProfileIntoEditor(id: appState.aiConfig.activeProfile.id)
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(appState.aiConfig.profiles.count <= 1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(minWidth: 195, maxWidth: 230)

                // Right: Model Editor
                Form {
                    Section("Model Identity") {
                        TextField("Profile Name", text: $displayName)
                        Picker("Provider Preset", selection: $preset) {
                            ForEach(AIProviderPreset.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .onChange(of: preset) { _, newValue in
                            protocolKind = newValue.defaultProtocol
                            endpointURL = newValue.defaultEndpoint
                            if model.isEmpty || AIProviderPreset.allCases.map(\.defaultModel).contains(model) {
                                model = newValue.defaultModel
                            }
                            if displayName.isEmpty || displayName.contains(": ") {
                                displayName = "\(newValue.rawValue): \(model)"
                            }
                            fetchedModels = []
                        }

                        Picker("API Protocol", selection: $protocolKind) {
                            ForEach(AIProtocolKind.allCases) { kind in
                                Text(kind.rawValue).tag(kind)
                            }
                        }
                    }

                    Section("Endpoint & Credentials") {
                        TextField("Endpoint URL (full or base URL)", text: $endpointURL)
                            .font(.system(.callout, design: .monospaced))

                        HStack(spacing: 8) {
                            TextField("Model ID (custom allowed)", text: $model)
                                .font(.system(.callout, design: .monospaced))

                            if !fetchedModels.isEmpty {
                                Menu {
                                    ForEach(fetchedModels, id: \.self) { m in
                                        Button(m) { model = m }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .help("Pick from fetched models")
                            }

                            Button {
                                Task { await fetchModels() }
                            } label: {
                                if isFetchingModels {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Fetch")
                                }
                            }
                            .controlSize(.small)
                            .help("Query /v1/models or Ollama /api/tags")
                        }

                        SecureField("API Key (optional for local Ollama/LM Studio)", text: $apiKey)
                    }

                    Section("Agent Behavior & Custom Headers") {
                        Toggle("Native Tool Calling (`tools` API)", isOn: $supportsNativeTools)
                            .help("Disable if your custom model only supports prompt-based JSON actions")

                        Stepper("Max Agent Steps: \(maxSteps)", value: $maxSteps, in: 1...20)

                        HStack {
                            Text("Temperature: \(String(format: "%.2f", temperature))")
                            Slider(value: $temperature, in: 0.0...1.0, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Custom HTTP Headers (optional, one `Key: Value` per line)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $customHeadersText)
                                .font(.system(.caption, design: .monospaced))
                                .frame(height: 52)
                                .padding(4)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .formStyle(.grouped)
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    Task { await runConnectionTest() }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Test Model", systemImage: "bolt.horizontal.circle")
                    }
                }
                .disabled(isTesting || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let statusFeedback {
                    Text(statusFeedback.message)
                        .font(.caption)
                        .foregroundStyle(statusFeedback.isError ? .red : .green)
                        .lineLimit(2)
                }

                Spacer()

                Button("Save Only") {
                    Task {
                        await saveCurrentProfile(select: false)
                    }
                }

                Button("Save & Activate") {
                    Task {
                        await saveCurrentProfile(select: true)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 740, height: 540)
        .onAppear {
            loadProfileIntoEditor(id: appState.aiConfig.activeProfile.id)
        }
    }

    private func loadProfileIntoEditor(id: UUID) {
        guard let prof = appState.aiConfig.profiles.first(where: { $0.id == id }) ?? appState.aiConfig.profiles.first else {
            return
        }
        selectedProfileID = prof.id
        displayName = prof.name
        preset = prof.preset
        protocolKind = prof.protocolKind
        endpointURL = prof.endpointURL
        model = prof.model
        temperature = prof.temperature
        maxSteps = prof.maxSteps
        supportsNativeTools = prof.supportsNativeTools
        customHeadersText = prof.customHeaders
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
        apiKey = appState.loadAIApiKey(for: prof.id) ?? ""
        fetchedModels = []
        statusFeedback = nil
    }

    private func createNewCustomProfile() {
        let fresh = AIModelProfile(
            id: UUID(),
            name: "Custom Model \(appState.aiConfig.profiles.count + 1)",
            preset: .custom,
            protocolKind: .openAIChatCompletions,
            endpointURL: "https://api.example.com/v1/chat/completions",
            model: "custom-model"
        )
        Task {
            await appState.saveAIModelProfile(fresh, apiKey: "", select: true)
            loadProfileIntoEditor(id: fresh.id)
        }
    }

    private func buildProfileFromFields() -> AIModelProfile {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "\(preset.rawValue): \(trimmedModel)" : trimmedName
        return AIModelProfile(
            id: selectedProfileID,
            name: resolvedName,
            preset: preset,
            protocolKind: protocolKind,
            endpointURL: endpointURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: trimmedModel,
            temperature: temperature,
            maxSteps: maxSteps,
            supportsNativeTools: supportsNativeTools,
            customHeaders: parseHeaders(customHeadersText)
        )
    }

    private func parseHeaders(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result[key] = val }
        }
        return result
    }

    private func saveCurrentProfile(select: Bool) async {
        let profile = buildProfileFromFields()
        await appState.saveAIModelProfile(profile, apiKey: apiKey, select: select)
        statusFeedback = (false, "Saved '\(profile.name)'")
    }

    private func fetchModels() async {
        isFetchingModels = true
        statusFeedback = nil
        defer { isFetchingModels = false }
        do {
            let models = try await appState.aiService.fetchAvailableModels(
                endpointURL: endpointURL,
                protocolKind: protocolKind,
                apiKey: apiKey,
                customHeaders: parseHeaders(customHeadersText)
            )
            fetchedModels = models
            if let first = models.first, model.isEmpty || model == AIProviderPreset.custom.defaultModel {
                model = first
            }
            statusFeedback = (false, "Loaded \(models.count) model(s)")
        } catch {
            statusFeedback = (true, "Fetch failed: \(error.localizedDescription)")
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        statusFeedback = nil
        defer { isTesting = false }
        let prof = buildProfileFromFields()
        do {
            let ms = try await appState.aiService.testProfile(prof, apiKey: apiKey)
            statusFeedback = (false, String(format: "Connected (%@) in %.0f ms", prof.model, ms))
        } catch {
            statusFeedback = (true, error.localizedDescription)
        }
    }
}
