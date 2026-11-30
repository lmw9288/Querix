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
                Label(appState.t("Schema 感知 AI", "Schema-Aware AI"), systemImage: "sparkles")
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
                    Button(appState.t("配置自定义模型...", "Configure Custom Models...")) {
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
                .help(appState.t("配置 AI 模型", "Configure AI Models"))
            }

            Text(appState.t("仅发送表与列结构元数据（已缓存 \(appState.cachedColumnsByTable.count) 张表），业务行数据保留在本地。", "Only table & column metadata is sent (\(appState.cachedColumnsByTable.count) tables cached). Row data stays local."))
                .font(.caption2)
                .foregroundStyle(.secondary)

            TextField(appState.t("用自然语言描述需求（如：按部门统计薪资前 5 名）...", "Ask in natural language (e.g., Top 5 salaries by department)..."), text: $promptText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)

            HStack(spacing: 8) {
                Button {
                    Task { await runNL2SQL() }
                } label: {
                    if isGenerating {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(appState.t("生成 SQL", "Generate SQL"), systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isGenerating || promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let lastError, !lastError.isEmpty {
                    Button {
                        Task { await runDiagnose(errorOrPlan: lastError) }
                    } label: {
                        Label(appState.t("诊断报错", "Explain Error"), systemImage: "stethoscope")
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
                    Button(appState.t("插入编辑器", "Insert into Editor")) {
                        onInsertSQL(SchemaPromptBuilder.extractSQL(from: generatedOutput))
                    }
                    Button(appState.t("插入并运行", "Insert & Run")) {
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
        generatedOutput = ""
        defer { isGenerating = false }

        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: appState.activeProfile?.kind ?? .sqlite,
            databaseName: appState.activeProfile?.databaseName,
            columnsByTable: appState.cachedColumnsByTable
        )
        let semantic = appState.semanticContext(for: promptText)

        do {
            let finalSQL = try await appState.aiService.generateSQLStreaming(
                question: promptText,
                schemaContext: context,
                semanticContext: semantic,
                config: appState.aiConfig,
                apiKey: appState.loadAIApiKey()
            ) { chunk in
                await MainActor.run {
                    generatedOutput += chunk
                }
            }
            generatedOutput = finalSQL
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runDiagnose(errorOrPlan: String) async {
        isGenerating = true
        errorMessage = nil
        generatedOutput = ""
        defer { isGenerating = false }

        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: appState.activeProfile?.kind ?? .sqlite,
            databaseName: appState.activeProfile?.databaseName,
            columnsByTable: appState.cachedColumnsByTable
        )

        do {
            let full = try await appState.aiService.diagnoseQueryStreaming(
                sql: currentSQL,
                errorOrPlan: errorOrPlan,
                schemaContext: context,
                config: appState.aiConfig,
                apiKey: appState.loadAIApiKey()
            ) { chunk in
                await MainActor.run {
                    generatedOutput += chunk
                }
            }
            generatedOutput = full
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
    @State private var discoveredLocalModels: [DiscoveredLocalModel] = []
    @State private var isDiscoveringLocal: Bool = false
    @State private var isFetchingModels: Bool = false
    @State private var isTesting: Bool = false
    @State private var statusFeedback: (isError: Bool, message: String)?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("AI 模型与自定义端点设置", "AI Models & Custom Endpoints"), systemImage: "cpu")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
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
                            Label(appState.t("新增模型", "Add Custom"), systemImage: "plus")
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
                    Section(appState.t("模型基本信息", "Model Identity")) {
                        TextField(appState.t("配置名称", "Profile Name"), text: $displayName)
                        Picker(appState.t("服务商预设", "Provider Preset"), selection: $preset) {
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

                        Picker(appState.t("API 协议", "API Protocol"), selection: $protocolKind) {
                            ForEach(AIProtocolKind.allCases) { kind in
                                Text(kind.rawValue).tag(kind)
                            }
                        }
                    }

                    Section(appState.t("接口端点与凭证", "Endpoint & Credentials")) {
                        HStack {
                            Text(appState.t("本地模型自动发现 (Ollama / LM Studio)", "Local Models Auto-Discovery"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                Task {
                                    isDiscoveringLocal = true
                                    discoveredLocalModels = await LocalLLMDetector.discover()
                                    isDiscoveringLocal = false
                                    if discoveredLocalModels.isEmpty {
                                        statusFeedback = (true, appState.t("未检测到本地 Ollama (11434) 或 LM Studio (1234)", "No local Ollama (11434) or LM Studio (1234) found."))
                                    }
                                }
                            } label: {
                                if isDiscoveringLocal {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label(appState.t("扫描本地模型", "Scan Local"), systemImage: "dot.radiowaves.left.and.right")
                                        .font(.caption)
                                }
                            }
                            .controlSize(.small)
                        }

                        if !discoveredLocalModels.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(discoveredLocalModels) { item in
                                        Button("\(item.provider): \(item.modelName)") {
                                            preset = item.provider == "Ollama" ? .ollama : .lmStudio
                                            protocolKind = .openAIChatCompletions
                                            endpointURL = item.endpointURL
                                            model = item.modelName
                                            displayName = "\(item.provider): \(item.modelName)"
                                            apiKey = ""
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                        }

                        TextField(appState.t("端点 URL（完整地址或 Base URL）", "Endpoint URL (full or base URL)"), text: $endpointURL)
                            .font(.system(.callout, design: .monospaced))

                        HStack(spacing: 8) {
                            TextField(appState.t("模型 ID（支持自定义输入）", "Model ID (custom allowed)"), text: $model)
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
                                .help(appState.t("从已拉取列表选择模型", "Pick from fetched models"))
                            }

                            Button {
                                Task { await fetchModels() }
                            } label: {
                                if isFetchingModels {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(appState.t("拉取模型", "Fetch"))
                                }
                            }
                            .controlSize(.small)
                            .help(appState.t("查询 /v1/models 或 Ollama /api/tags", "Query /v1/models or Ollama /api/tags"))
                        }

                        SecureField(appState.t("API Key（本地 Ollama/LM Studio 可留空）", "API Key (optional for local Ollama/LM Studio)"), text: $apiKey)
                    }

                    Section(appState.t("Agent 行为与自定义请求头", "Agent Behavior & Custom Headers")) {
                        Toggle(appState.t("启用原生 Tool Calling（`tools` 接口）", "Native Tool Calling (`tools` API)"), isOn: $supportsNativeTools)
                            .help(appState.t("如果自定义模型不支持原生 tools，请关闭此项回退为 JSON 指令", "Disable if your custom model only supports prompt-based JSON actions"))

                        Stepper(appState.t("最大执行步数：\(maxSteps)", "Max Agent Steps: \(maxSteps)"), value: $maxSteps, in: 1...20)

                        HStack {
                            Text(appState.t("温度 (Temperature): \(String(format: "%.2f", temperature))", "Temperature: \(String(format: "%.2f", temperature))"))
                            Slider(value: $temperature, in: 0.0...1.0, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(appState.t("自定义 HTTP 请求头（可选，每行一个 `Key: Value`）", "Custom HTTP Headers (optional, one `Key: Value` per line)"))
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
                        Label(appState.t("测试模型", "Test Model"), systemImage: "bolt.horizontal.circle")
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

                Button(appState.t("仅保存", "Save Only")) {
                    Task {
                        await saveCurrentProfile(select: false)
                    }
                }

                Button(appState.t("保存并启用", "Save & Activate")) {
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
        statusFeedback = (false, appState.t("已保存 '\(profile.name)'", "Saved '\(profile.name)'"))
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
            statusFeedback = (false, appState.t("已拉取 \(models.count) 个模型", "Loaded \(models.count) model(s)"))
        } catch {
            statusFeedback = (true, appState.t("拉取失败：\(error.localizedDescription)", "Fetch failed: \(error.localizedDescription)"))
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        statusFeedback = nil
        defer { isTesting = false }
        let prof = buildProfileFromFields()
        do {
            let ms = try await appState.aiService.testProfile(prof, apiKey: apiKey)
            statusFeedback = (false, appState.t(
                String(format: "连接成功 (%@)，耗时 %.0f ms", prof.model, ms),
                String(format: "Connected (%@) in %.0f ms", prof.model, ms)
            ))
        } catch {
            statusFeedback = (true, error.localizedDescription)
        }
    }
}
