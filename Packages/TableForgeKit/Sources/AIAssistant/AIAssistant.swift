import Foundation
import TableForgeCore

public enum AIProviderPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case ollama = "Ollama (Local)"
    case openAICompatible = "OpenAI-Compatible"

    public var id: String { rawValue }

    public var defaultEndpoint: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1/chat/completions"
        case .openAICompatible: return "https://api.openai.com/v1/chat/completions"
        }
    }

    public var defaultModel: String {
        switch self {
        case .ollama: return "qwen2.5-coder:7b"
        case .openAICompatible: return "gpt-4o-mini"
        }
    }
}

public struct AIConfiguration: Codable, Sendable, Equatable {
    public var preset: AIProviderPreset
    public var endpointURL: String
    public var model: String

    public init(
        preset: AIProviderPreset = .ollama,
        endpointURL: String = AIProviderPreset.ollama.defaultEndpoint,
        model: String = AIProviderPreset.ollama.defaultModel
    ) {
        self.preset = preset
        self.endpointURL = endpointURL
        self.model = model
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
}

public actor AIService {
    public init() {}

    public func generateSQL(
        question: String,
        schemaContext: String,
        config: AIConfiguration,
        apiKey: String?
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
        let userPrompt = """
        \(schemaContext)

        Request:
        \(trimmedQuestion)
        """
        let raw = try await completeChat(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            apiKey: apiKey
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
            config: config,
            apiKey: apiKey
        )
    }

    private func completeChat(
        systemPrompt: String,
        userPrompt: String,
        config: AIConfiguration,
        apiKey: String?
    ) async throws -> String {
        guard let url = URL(string: config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AIServiceError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let bodyPayload = ChatCompletionRequest(
            model: config.model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userPrompt)
            ],
            temperature: 0.1
        )
        request.httpBody = try JSONEncoder().encode(bodyPayload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errBody = String(data: data, encoding: .utf8) ?? ""
            throw AIServiceError.httpError(statusCode: http.statusCode, body: errBody)
        }

        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content else {
            throw AIServiceError.invalidResponse
        }
        return content
    }
}

private struct ChatCompletionRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let temperature: Double
}

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
    }
    let choices: [Choice]
}
