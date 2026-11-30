import Foundation
import TableForgeCore

public enum AIProtocolKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case openAIChatCompletions = "OpenAI Chat Completions"
    case anthropicMessages = "Anthropic Messages"

    public var id: String { rawValue }
}

public enum AIProviderPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case ollama = "Ollama (Local)"
    case lmStudio = "LM Studio (Local)"
    case openAICompatible = "OpenAI-Compatible"
    case deepSeek = "DeepSeek"
    case qwen = "Qwen (DashScope)"
    case openRouter = "OpenRouter"
    case anthropic = "Anthropic (Claude)"
    case custom = "Custom Model"

    public var id: String { rawValue }

    public var defaultProtocol: AIProtocolKind {
        switch self {
        case .anthropic: return .anthropicMessages
        default: return .openAIChatCompletions
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1/chat/completions"
        case .lmStudio: return "http://localhost:1234/v1/chat/completions"
        case .openAICompatible: return "https://api.openai.com/v1/chat/completions"
        case .deepSeek: return "https://api.deepseek.com/chat/completions"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        case .openRouter: return "https://openrouter.ai/api/v1/chat/completions"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .custom: return "https://api.example.com/v1/chat/completions"
        }
    }

    public var defaultModel: String {
        switch self {
        case .ollama: return "qwen2.5-coder:7b"
        case .lmStudio: return "local-model"
        case .openAICompatible: return "gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .openRouter: return "anthropic/claude-3.5-sonnet"
        case .anthropic: return "claude-3-5-sonnet-latest"
        case .custom: return "my-custom-model"
        }
    }
}

public struct AIModelProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var preset: AIProviderPreset
    public var protocolKind: AIProtocolKind
    public var endpointURL: String
    public var model: String
    public var temperature: Double
    public var maxSteps: Int
    public var supportsNativeTools: Bool
    public var customHeaders: [String: String]

    public init(
        id: UUID = UUID(),
        name: String? = nil,
        preset: AIProviderPreset = .ollama,
        protocolKind: AIProtocolKind? = nil,
        endpointURL: String? = nil,
        model: String? = nil,
        temperature: Double = 0.1,
        maxSteps: Int = 8,
        supportsNativeTools: Bool = true,
        customHeaders: [String: String] = [:]
    ) {
        self.id = id
        self.preset = preset
        self.protocolKind = protocolKind ?? preset.defaultProtocol
        self.endpointURL = endpointURL ?? preset.defaultEndpoint
        let resolvedModel = model ?? preset.defaultModel
        self.model = resolvedModel
        self.name = name ?? "\(preset.rawValue): \(resolvedModel)"
        self.temperature = temperature
        self.maxSteps = max(1, min(maxSteps, 20))
        self.supportsNativeTools = supportsNativeTools
        self.customHeaders = customHeaders
    }
}

public struct AIConfiguration: Codable, Sendable, Equatable {
    public var preset: AIProviderPreset
    public var endpointURL: String
    public var model: String
    public var profiles: [AIModelProfile]
    public var selectedProfileID: UUID?

    public var activeProfile: AIModelProfile {
        if let selectedProfileID,
           let matched = profiles.first(where: { $0.id == selectedProfileID }) {
            return matched
        }
        if let first = profiles.first {
            return first
        }
        return AIModelProfile(
            name: "\(preset.rawValue): \(model)",
            preset: preset,
            protocolKind: preset.defaultProtocol,
            endpointURL: endpointURL,
            model: model
        )
    }

    public init(
        preset: AIProviderPreset = .ollama,
        endpointURL: String = AIProviderPreset.ollama.defaultEndpoint,
        model: String = AIProviderPreset.ollama.defaultModel,
        profiles: [AIModelProfile]? = nil,
        selectedProfileID: UUID? = nil
    ) {
        self.preset = preset
        self.endpointURL = endpointURL
        self.model = model
        if let profiles, !profiles.isEmpty {
            self.profiles = profiles
            self.selectedProfileID = selectedProfileID ?? profiles.first?.id
        } else {
            let initial = AIModelProfile(
                name: "\(preset.rawValue): \(model)",
                preset: preset,
                protocolKind: preset.defaultProtocol,
                endpointURL: endpointURL,
                model: model
            )
            self.profiles = [initial]
            self.selectedProfileID = initial.id
        }
    }

    enum CodingKeys: String, CodingKey {
        case preset, endpointURL, model, profiles, selectedProfileID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = try c.decodeIfPresent(AIProviderPreset.self, forKey: .preset) ?? .ollama
        let decodedURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? decodedPreset.defaultEndpoint
        let decodedModel = try c.decodeIfPresent(String.self, forKey: .model) ?? decodedPreset.defaultModel
        let decodedProfiles = try c.decodeIfPresent([AIModelProfile].self, forKey: .profiles) ?? []
        let decodedSelectedID = try c.decodeIfPresent(UUID.self, forKey: .selectedProfileID)

        if decodedProfiles.isEmpty {
            let migrated = AIModelProfile(
                name: "\(decodedPreset.rawValue): \(decodedModel)",
                preset: decodedPreset,
                protocolKind: decodedPreset.defaultProtocol,
                endpointURL: decodedURL,
                model: decodedModel
            )
            self.profiles = [migrated]
            self.selectedProfileID = migrated.id
            self.preset = decodedPreset
            self.endpointURL = decodedURL
            self.model = decodedModel
        } else {
            self.profiles = decodedProfiles
            let active = decodedSelectedID.flatMap { id in decodedProfiles.first { $0.id == id } } ?? decodedProfiles[0]
            self.selectedProfileID = active.id
            self.preset = active.preset
            self.endpointURL = active.endpointURL
            self.model = active.model
        }
    }

    public mutating func selectProfile(_ id: UUID) {
        guard let matched = profiles.first(where: { $0.id == id }) else { return }
        selectedProfileID = matched.id
        preset = matched.preset
        endpointURL = matched.endpointURL
        model = matched.model
    }

    public mutating func upsertProfile(_ profile: AIModelProfile, select: Bool = true) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if select || selectedProfileID == profile.id || selectedProfileID == nil {
            selectProfile(profile.id)
        }
    }

    public mutating func deleteProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        if profiles.isEmpty {
            let fallback = AIModelProfile(preset: .ollama)
            profiles = [fallback]
            selectProfile(fallback.id)
        } else if selectedProfileID == id || selectedProfileID == nil {
            selectProfile(profiles[0].id)
        }
    }
}

public enum AIServiceError: Error, LocalizedError, Sendable {
    case invalidEndpoint
    case emptyPrompt
    case httpError(statusCode: Int, body: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid AI endpoint URL."
        case .emptyPrompt:
            return "Prompt cannot be empty."
        case .httpError(let statusCode, let body):
            return "AI request failed (HTTP \(statusCode)): \(body)"
        case .invalidResponse:
            return "Unable to parse response from AI endpoint."
        }
    }
}

public enum AIEndpointHelper {
    /// Normalizes base URLs (e.g. `http://localhost:11434`, `https://api.deepseek.com/v1`) into full completion endpoints.
    public static func normalizeCompletionURL(_ raw: String, protocolKind: AIProtocolKind) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed) else {
            return nil
        }
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch protocolKind {
        case .openAIChatCompletions:
            if path.isEmpty {
                comps.path = "/v1/chat/completions"
            } else if path.hasSuffix("v1") || path.hasSuffix("compatible-mode/v1") || path.hasSuffix("api/v1") {
                comps.path = "/" + path + "/chat/completions"
            } else if path.hasSuffix("chat/completions") || path.hasSuffix("completions") || path.hasSuffix("api/chat") {
                comps.path = "/" + path
            } else {
                // Leave explicit custom paths intact unless user gave bare domain or /v1 base.
                comps.path = "/" + path
            }
        case .anthropicMessages:
            if path.isEmpty {
                comps.path = "/v1/messages"
            } else if path.hasSuffix("v1") {
                comps.path = "/" + path + "/messages"
            } else {
                comps.path = "/" + path
            }
        }
        return comps.url
    }

    public static func modelsListURL(from endpoint: String) -> URL? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed) else { return nil }
        var path = comps.path
        if path.hasSuffix("/chat/completions") {
            path = String(path.dropLast("/chat/completions".count)) + "/models"
        } else if path.hasSuffix("/messages") {
            path = String(path.dropLast("/messages".count)) + "/models"
        } else if path.isEmpty || path == "/" {
            path = "/v1/models"
        } else if path.hasSuffix("/v1") || path.hasSuffix("/v1/") {
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            path = "/" + path + "/models"
        } else if !path.hasSuffix("/models") {
            path = "/v1/models"
        }
        comps.path = path
        return comps.url
    }

    public static func ollamaTagsURL(from endpoint: String) -> URL? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed) else { return nil }
        comps.path = "/api/tags"
        return comps.url
    }
}

public enum SchemaPromptBuilder {
    /// Builds a schema-only context summary (never includes row data).
    public static func buildSchemaContext(
        dialectKind: DatabaseKind,
        databaseName: String?,
        columnsByTable: [String: [ColumnMetadata]]
    ) -> String {
        var lines: [String] = []
        lines.append("Database Dialect: \(dialectKind.displayName)")
        if let databaseName, !databaseName.isEmpty {
            lines.append("Database: \(databaseName)")
        }
        lines.append("Tables (schema metadata only, no row data):")
        for table in columnsByTable.keys.sorted() {
            let cols = columnsByTable[table] ?? []
            let colDescs = cols.map { col in
                var parts = [col.name]
                if !col.declaredType.isEmpty { parts.append(col.declaredType) }
                if col.isPrimaryKey { parts.append("PK") }
                if !col.isNullable { parts.append("NOT NULL") }
                return parts.joined(separator: " ")
            }.joined(separator: ", ")
            lines.append("- \(table)(\(colDescs))")
        }
        return lines.joined(separator: "\n")
    }

    public static func extractSQL(from response: String) -> String {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if let startRange = trimmed.range(of: "```sql", options: .caseInsensitive),
           let endRange = trimmed.range(of: "```", range: startRange.upperBound..<trimmed.endIndex) {
            return String(trimmed[startRange.upperBound..<endRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let startRange = trimmed.range(of: "```"),
           let endRange = trimmed.range(of: "```", range: startRange.upperBound..<trimmed.endIndex) {
            return String(trimmed[startRange.upperBound..<endRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }
}

public actor AIConfigStore {
    private let baseDirectory: URL
    private let fileURL: URL

    public init(baseDirectory: URL? = nil) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("TableForge", isDirectory: true)
        }
        self.baseDirectory = dir
        self.fileURL = dir.appendingPathComponent("ai_config.json")
    }

    public func load() -> AIConfiguration {
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(AIConfiguration.self, from: data) else {
            return AIConfiguration()
        }
        return config
    }

    public func save(_ config: AIConfiguration) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
    }

    public func loadAgentMessages(connectionID: UUID) -> [AgentChatMessage] {
        let url = agentHistoryURL(for: connectionID)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([AgentChatMessage].self, from: data)) ?? []
    }

    public func saveAgentMessages(_ messages: [AgentChatMessage], connectionID: UUID, maxEntries: Int = 80) throws {
        let dir = baseDirectory.appendingPathComponent("agent_chats", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let clipped = messages.count > maxEntries ? Array(messages.suffix(maxEntries)) : messages
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(clipped)
        try data.write(to: agentHistoryURL(for: connectionID), options: .atomic)
    }

    private func agentHistoryURL(for connectionID: UUID) -> URL {
        baseDirectory
            .appendingPathComponent("agent_chats", isDirectory: true)
            .appendingPathComponent("\(connectionID.uuidString).json")
    }
}

public actor AIService {
    public init() {}

    public func fetchAvailableModels(
        endpointURL: String,
        protocolKind: AIProtocolKind,
        apiKey: String?,
        customHeaders: [String: String] = [:]
    ) async throws -> [String] {
        // Try OpenAI-compatible /v1/models first, then Ollama /api/tags fallback if localhost/Ollama.
        if let modelsURL = AIEndpointHelper.modelsListURL(from: endpointURL) {
            var req = URLRequest(url: modelsURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 15
            applyAuthAndHeaders(to: &req, protocolKind: protocolKind, apiKey: apiKey, customHeaders: customHeaders)

            if let (data, response) = try? await URLSession.shared.data(for: req),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) {
                let ids = decoded.data.map(\.id).sorted()
                if !ids.isEmpty { return ids }
            }
        }

        if let tagsURL = AIEndpointHelper.ollamaTagsURL(from: endpointURL) {
            var req = URLRequest(url: tagsURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(OllamaTagsResponse.self, from: data) {
                return decoded.models.map(\.name).sorted()
            }
        }

        throw AIServiceError.invalidResponse
    }

    public func testProfile(_ profile: AIModelProfile, apiKey: String?) async throws -> Double {
        let start = DispatchTime.now()
        let runner = AgentRunner()
        let emptyToolbox = DatabaseAgentToolbox(
            context: AgentRuntimeContext(dialectKind: .sqlite, databaseName: nil, activeDatabases: [], mode: .schemaOnly),
            connectionResolver: { _ in nil }
        )
        _ = try await runner.run(
            prompt: "Reply with OK.",
            context: AgentRuntimeContext(dialectKind: .sqlite, databaseName: nil, activeDatabases: [], mode: .schemaOnly),
            toolbox: emptyToolbox,
            profile: profile,
            apiKey: apiKey,
            maxSteps: 1
        )
        return Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
    }

    public func generateSQL(
        question: String,
        schemaContext: String,
        semanticContext: String = "",
        config: AIConfiguration,
        apiKey: String?
    ) async throws -> String {
        try await generateSQLStreaming(
            question: question,
            schemaContext: schemaContext,
            semanticContext: semanticContext,
            config: config,
            apiKey: apiKey,
            onDelta: nil
        )
    }

    public func generateSQLStreaming(
        question: String,
        schemaContext: String,
        semanticContext: String = "",
        config: AIConfiguration,
        apiKey: String?,
        onDelta: (@Sendable (String) async -> Void)?
    ) async throws -> String {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else {
            throw AIServiceError.emptyPrompt
        }

        let systemPrompt = """
        You are an expert SQL assistant for a macOS database client.
        Return ONLY valid SQL matching the target dialect in a ```sql code block, with no extra commentary unless necessary as SQL comments.
        Only reference tables and columns present in the provided schema.
        """
        let extraContext = semanticContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt = """
        \(schemaContext)
        \(extraContext.isEmpty ? "" : "\n\(extraContext)\n")
        Request:
        \(trimmedQuestion)
        """
        let raw = try await completeChat(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            profile: config.activeProfile,
            apiKey: apiKey,
            onDelta: onDelta
        )
        return SchemaPromptBuilder.extractSQL(from: raw)
    }

    public func diagnoseQuery(
        sql: String,
        errorOrPlan: String,
        schemaContext: String,
        config: AIConfiguration,
        apiKey: String?
    ) async throws -> String {
        try await diagnoseQueryStreaming(
            sql: sql,
            errorOrPlan: errorOrPlan,
            schemaContext: schemaContext,
            config: config,
            apiKey: apiKey,
            onDelta: nil
        )
    }

    public func diagnoseQueryStreaming(
        sql: String,
        errorOrPlan: String,
        schemaContext: String,
        config: AIConfiguration,
        apiKey: String?,
        onDelta: (@Sendable (String) async -> Void)?
    ) async throws -> String {
        let systemPrompt = """
        You are an expert SQL performance and debugging assistant.
        Give concise, actionable root-cause analysis and a corrected or optimized SQL snippet when appropriate.
        """
        let userPrompt = """
        \(schemaContext)

        SQL:
        ```sql
        \(sql)
        ```

        Error / Execution Output:
        \(errorOrPlan)
        """
        return try await completeChat(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            profile: config.activeProfile,
            apiKey: apiKey,
            onDelta: onDelta
        )
    }

    private func completeChat(
        systemPrompt: String,
        userPrompt: String,
        profile: AIModelProfile,
        apiKey: String?,
        onDelta: (@Sendable (String) async -> Void)? = nil
    ) async throws -> String {
        let transport = URLSessionAgentTransport()
        let req = AgentChatRequest(
            model: profile.model,
            messages: [
                AgentWireMessage(role: "system", content: systemPrompt),
                AgentWireMessage(role: "user", content: userPrompt)
            ],
            tools: nil,
            temperature: profile.temperature
        )
        let choice: AgentChatChoice
        if let onDelta {
            choice = try await transport.completeStreaming(request: req, profile: profile, apiKey: apiKey, onTextDelta: onDelta)
        } else {
            choice = try await transport.complete(request: req, profile: profile, apiKey: apiKey)
        }
        guard let content = choice.content else {
            throw AIServiceError.invalidResponse
        }
        return content
    }

    private func applyAuthAndHeaders(
        to request: inout URLRequest,
        protocolKind: AIProtocolKind,
        apiKey: String?,
        customHeaders: [String: String]
    ) {
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            switch protocolKind {
            case .openAIChatCompletions:
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            case .anthropicMessages:
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
        }
        for (key, value) in customHeaders {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                request.setValue(value, forHTTPHeaderField: trimmedKey)
            }
        }
    }
}

private struct OpenAIModelsResponse: Decodable {
    struct ModelItem: Decodable {
        let id: String
    }
    let data: [ModelItem]
}

private struct OllamaTagsResponse: Decodable {
    struct ModelItem: Decodable {
        let name: String
    }
    let models: [ModelItem]
}

public struct DiscoveredLocalModel: Identifiable, Sendable, Hashable {
    public var id: String { "\(provider):\(endpointURL):\(modelName)" }
    public let provider: String
    public let endpointURL: String
    public let modelName: String

    public init(provider: String, endpointURL: String, modelName: String) {
        self.provider = provider
        self.endpointURL = endpointURL
        self.modelName = modelName
    }
}

public enum LocalLLMDetector {
    /// Probes local Ollama (11434) and LM Studio (1234) endpoints with a short timeout.
    public static func discover() async -> [DiscoveredLocalModel] {
        await withTaskGroup(of: [DiscoveredLocalModel].self) { group in
            group.addTask { await probeOllama() }
            group.addTask { await probeLMStudio() }
            var merged: [DiscoveredLocalModel] = []
            for await batch in group {
                merged.append(contentsOf: batch)
            }
            return merged
        }
    }

    private static func probeOllama() async -> [DiscoveredLocalModel] {
        guard let url = URL(string: "http://127.0.0.1:11434/api/tags") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(OllamaTagsResponse.self, from: data) else {
            return []
        }
        return decoded.models.map {
            DiscoveredLocalModel(
                provider: "Ollama",
                endpointURL: "http://127.0.0.1:11434/v1/chat/completions",
                modelName: $0.name
            )
        }
    }

    private static func probeLMStudio() async -> [DiscoveredLocalModel] {
        guard let url = URL(string: "http://127.0.0.1:1234/v1/models") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else {
            return []
        }
        return decoded.data.map {
            DiscoveredLocalModel(
                provider: "LM Studio",
                endpointURL: "http://127.0.0.1:1234/v1/chat/completions",
                modelName: $0.id
            )
        }
    }
}
