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
                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Configure AI Endpoint")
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

    @State private var preset: AIProviderPreset = .ollama
    @State private var endpointURL: String = ""
    @State private var model: String = ""
    @State private var apiKey: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("AI Assistant Settings")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
            }
            .padding()

            Divider()

            Form {
                Picker("Provider Preset", selection: $preset) {
                    ForEach(AIProviderPreset.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .onChange(of: preset) { _, newValue in
                    endpointURL = newValue.defaultEndpoint
                    model = newValue.defaultModel
                }

                TextField("Chat Completions Endpoint", text: $endpointURL)
                TextField("Model", text: $model)
                SecureField("API Key (Optional for Ollama, stored in Keychain)", text: $apiKey)
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Save") {
                    let config = AIConfiguration(preset: preset, endpointURL: endpointURL, model: model)
                    Task {
                        await appState.saveAIConfiguration(config, apiKey: apiKey)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 480, height: 320)
        .onAppear {
            preset = appState.aiConfig.preset
            endpointURL = appState.aiConfig.endpointURL
            model = appState.aiConfig.model
            apiKey = appState.loadAIApiKey() ?? ""
        }
    }
}
