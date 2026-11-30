import Foundation
import TableForgeCore

public enum AgentExecutionMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case readOnlyExplore = "Read-Only Explore"
    case schemaOnly = "Schema Only"

    public var id: String { rawValue }

    public var subtitle: String {
        switch self {
        case .readOnlyExplore:
            return "Allows read-only SELECT / EXPLAIN queries; writes require approval"
        case .schemaOnly:
            return "Metadata & DDL only; zero table row access"
        }
    }
}

public struct AgentRuntimeContext: Sendable {
    public let dialectKind: DatabaseKind
    public let databaseName: String?
    public let activeDatabases: [String]
    public let mode: AgentExecutionMode
    public let isConnectionReadOnly: Bool
    public let isProduction: Bool
    public let activeTabSummary: String?
    public let pinnedTables: [String]
    public let pinnedSchemaText: String?
    public let maskQueryResultsForLLM: Bool
    public let maskingRules: [DataMaskingRule]
    public let semanticContextBlock: String

    public init(
        dialectKind: DatabaseKind,
        databaseName: String?,
        activeDatabases: [String],
        mode: AgentExecutionMode = .readOnlyExplore,
        isConnectionReadOnly: Bool = false,
        isProduction: Bool = false,
        activeTabSummary: String? = nil,
        pinnedTables: [String] = [],
        pinnedSchemaText: String? = nil,
        maskQueryResultsForLLM: Bool = false,
        maskingRules: [DataMaskingRule] = DataMaskingEngine.defaultRules,
        semanticContextBlock: String = ""
    ) {
        self.dialectKind = dialectKind
        self.databaseName = databaseName
        self.activeDatabases = activeDatabases
        self.mode = mode
        self.isConnectionReadOnly = isConnectionReadOnly
        self.isProduction = isProduction
        self.activeTabSummary = activeTabSummary
        self.pinnedTables = pinnedTables
        self.pinnedSchemaText = pinnedSchemaText
        self.maskQueryResultsForLLM = maskQueryResultsForLLM
        self.maskingRules = maskingRules
        self.semanticContextBlock = semanticContextBlock
    }
}

public struct AgentToolStep: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let toolName: String
    public let argumentsSummary: String
    public let sqlExecuted: String?
    public let outputSummary: String
    public let rawOutput: String
    public let durationMs: Double
    public let succeeded: Bool

    public init(
        id: UUID = UUID(),
        toolName: String,
        argumentsSummary: String,
        sqlExecuted: String? = nil,
        outputSummary: String,
        rawOutput: String,
        durationMs: Double,
        succeeded: Bool
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsSummary = argumentsSummary
        self.sqlExecuted = sqlExecuted
        self.outputSummary = outputSummary
        self.rawOutput = rawOutput
        self.durationMs = durationMs
        self.succeeded = succeeded
    }
}

public enum AgentProposalStatus: Sendable, Equatable, Codable {
    case pending
    case executed(affectedRows: Int)
    case rejected
    case failed(String)
}

public struct AgentMutationProposal: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public var sql: String
    public let database: String?
    public let reason: String
    public let risk: SQLSafetyRisk
    public let estimatedAffectedRows: Int64?
    public var status: AgentProposalStatus

    public var isDestructive: Bool {
        switch risk {
        case .dangerousWithoutWhere, .destructiveDDL: return true
        case .safe, .mutating: return false
        }
    }

    public var riskLabel: String {
        switch risk {
        case .safe: return "SAFE"
        case .mutating(let verb): return "WRITE (\(verb))"
        case .dangerousWithoutWhere(let verb): return "NO WHERE (\(verb))"
        case .destructiveDDL(let verb): return "DDL (\(verb))"
        }
    }

    public init(
        id: UUID = UUID(),
        sql: String,
        database: String? = nil,
        reason: String,
        risk: SQLSafetyRisk,
        estimatedAffectedRows: Int64? = nil,
        status: AgentProposalStatus = .pending
    ) {
        self.id = id
        self.sql = sql
        self.database = database
        self.reason = reason
        self.risk = risk
        self.estimatedAffectedRows = estimatedAffectedRows
        self.status = status
    }
}

public struct AgentChatMessage: Identifiable, Sendable, Equatable, Codable {
    public enum Role: String, Sendable, Equatable, Codable {
        case user
        case assistant
        case error
    }

    public let id: UUID
    public let role: Role
    public var content: String
    public var toolSteps: [AgentToolStep]
    public var extractedSQL: String?
    public var queryPreviews: [QueryResult]
    public var proposals: [AgentMutationProposal]
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        toolSteps: [AgentToolStep] = [],
        extractedSQL: String? = nil,
        queryPreviews: [QueryResult] = [],
        proposals: [AgentMutationProposal] = [],
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.toolSteps = toolSteps
        self.extractedSQL = extractedSQL
        self.queryPreviews = queryPreviews
        self.proposals = proposals
        self.timestamp = timestamp
    }
}

public struct AgentConversationTurn: Sendable, Equatable {
    public enum Role: String, Sendable {
        case user
        case assistant
    }

    public let role: Role
    public let content: String

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

public enum AgentRunProgress: Sendable {
    case stepStarted(toolName: String, summary: String)
    case stepCompleted(AgentToolStep)
    case tokenDelta(String)
}

public struct AgentRunResult: Sendable {
    public let answer: String
    public let toolSteps: [AgentToolStep]
    public let extractedSQL: String?
    public let queryPreviews: [QueryResult]
    public let proposals: [AgentMutationProposal]

    public init(
        answer: String,
        toolSteps: [AgentToolStep],
        extractedSQL: String?,
        queryPreviews: [QueryResult],
        proposals: [AgentMutationProposal]
    ) {
        self.answer = answer
        self.toolSteps = toolSteps
        self.extractedSQL = extractedSQL
        self.queryPreviews = queryPreviews
        self.proposals = proposals
    }
}

// MARK: - Transport & Wire Types

public struct AgentWireMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String?
    public let toolCalls: [AgentWireToolCall]?
    public let toolCallId: String?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case toolCalls = "tool_calls"
        case toolCallId = "tool_call_id"
    }

    public init(
        role: String,
        content: String?,
        toolCalls: [AgentWireToolCall]? = nil,
        toolCallId: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
    }
}

public struct AgentWireToolCall: Codable, Sendable, Equatable {
    public struct FunctionCall: Codable, Sendable, Equatable {
        public let name: String
        public let arguments: String

        public init(name: String, arguments: String) {
            self.name = name
            self.arguments = arguments
        }
    }

    public let id: String
    public let type: String
    public let function: FunctionCall

    public init(id: String, type: String = "function", function: FunctionCall) {
        self.id = id
        self.type = type
        self.function = function
    }
}

public struct AgentToolDefinitionPayload: Encodable, Sendable {
    public struct FunctionDef: Encodable, Sendable {
        public let name: String
        public let description: String
        public let parameters: JSONSchemaObject

        public init(name: String, description: String, parameters: JSONSchemaObject) {
            self.name = name
            self.description = description
            self.parameters = parameters
        }
    }

    public let type: String
    public let function: FunctionDef

    public init(name: String, description: String, parameters: JSONSchemaObject) {
        self.type = "function"
        self.function = FunctionDef(name: name, description: description, parameters: parameters)
    }
}

public struct JSONSchemaObject: Encodable, Sendable {
    public struct Property: Encodable, Sendable {
        public let type: String
        public let description: String

        public init(type: String, description: String) {
            self.type = type
            self.description = description
        }
    }

    public let type: String = "object"
    public let properties: [String: Property]
    public let required: [String]

    public init(properties: [String: Property], required: [String] = []) {
        self.properties = properties
        self.required = required
    }
}

public struct AgentChatRequest: Encodable, Sendable {
    public let model: String
    public let messages: [AgentWireMessage]
    public let tools: [AgentToolDefinitionPayload]?
    public let temperature: Double?
    public let stream: Bool?

    public init(
        model: String,
        messages: [AgentWireMessage],
        tools: [AgentToolDefinitionPayload]?,
        temperature: Double? = 0.1,
        stream: Bool? = nil
    ) {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.temperature = temperature
        self.stream = stream
    }
}

public struct AgentChatChoice: Sendable {
    public let content: String?
    public let toolCalls: [AgentWireToolCall]

    public init(content: String? = nil, toolCalls: [AgentWireToolCall] = []) {
        self.content = content
        self.toolCalls = toolCalls
    }
}

public protocol AgentChatTransport: Sendable {
    func complete(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?
    ) async throws -> AgentChatChoice

    func completeStreaming(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> AgentChatChoice
}

public extension AgentChatTransport {
    func completeStreaming(
        request: AgentChatRequest,
        profile: AIModelProfile,
        apiKey: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> AgentChatChoice {
        let choice = try await complete(request: request, profile: profile, apiKey: apiKey)
        if let content = choice.content, !content.isEmpty {
            await onTextDelta(content)
        }
        return choice
    }
}
