import Foundation
import Testing
@testable import AIAssistant
@testable import TableForgeCore

@Suite("AIAssistant Tests")
struct AIAssistantTests {
    @Test("Builds schema-only context and extracts SQL from markdown blocks")
    func schemaContextAndExtraction() {
        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: .postgresql,
            databaseName: "app_db",
            columnsByTable: [
                "users": [
                    ColumnMetadata(name: "id", declaredType: "integer", isNullable: false, isPrimaryKey: true),
                    ColumnMetadata(name: "email", declaredType: "text", isNullable: false)
                ]
            ]
        )
        #expect(context.contains("Database Dialect: PostgreSQL"))
        #expect(context.contains("users(id integer PK NOT NULL, email text NOT NULL)"))

        let fenced = """
        Here is your query:
        ```sql
        SELECT id, email FROM users WHERE id > 10;
        ```
        """
        #expect(SchemaPromptBuilder.extractSQL(from: fenced) == "SELECT id, email FROM users WHERE id > 10;")
    }

    @Test("Persists and loads AI configuration")
    func configStorePersistence() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_ai_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AIConfigStore(baseDirectory: dir)
        let cfg = AIConfiguration(
            preset: .openAICompatible,
            endpointURL: "https://api.example.com/v1/chat/completions",
            model: "gpt-4o-mini"
        )
        try await store.save(cfg)
        let loaded = await store.load()
        #expect(loaded == cfg)
    }

    @Test("AgentRunner executes multi-step tool calling, enforces read-only & schema-only rules, and records proposals")
    func agentRunnerMultiStepAndSafety() async throws {
        let conn = MockAgentDatabaseConnection()
        let exploreCtx = AgentRuntimeContext(
            dialectKind: .sqlite,
            databaseName: "main",
            activeDatabases: ["main"],
            mode: .readOnlyExplore
        )
        let toolbox = DatabaseAgentToolbox(context: exploreCtx) { _ in conn }

        // Test 1: Multi-step native tool_calls loop (list_tables -> run_readonly_query -> propose_mutation -> final answer)
        let transport = ScriptedAgentTransport(choices: [
            AgentChatChoice(
                content: nil,
                toolCalls: [AgentWireToolCall(id: "c1", function: .init(name: "list_tables", arguments: "{}"))]
            ),
            AgentChatChoice(
                content: nil,
                toolCalls: [AgentWireToolCall(id: "c2", function: .init(name: "run_readonly_query", arguments: #"{"sql":"SELECT COUNT(*) AS cnt FROM orders;"}"#))]
            ),
            AgentChatChoice(
                content: nil,
                toolCalls: [AgentWireToolCall(id: "c3", function: .init(name: "propose_mutation", arguments: #"{"sql":"DELETE FROM orders WHERE status = 'expired';","reason":"Clean up expired orders"}"#))]
            ),
            AgentChatChoice(
                content: "Found 42 orders. Suggested cleanup is ready for approval:\n```sql\nSELECT COUNT(*) AS cnt FROM orders;\n```",
                toolCalls: []
            )
        ])

        let runner = AgentRunner(transport: transport)
        let res = try await runner.run(
            prompt: "Check orders and propose cleanup",
            context: exploreCtx,
            toolbox: toolbox,
            config: AIConfiguration(),
            apiKey: nil
        )
        #expect(res.toolSteps.count == 3)
        #expect(res.toolSteps[0].succeeded)
        #expect(res.toolSteps[1].succeeded)
        #expect(res.queryPreviews.count == 1)
        #expect(res.proposals.count == 1)
        #expect(res.proposals[0].risk == .mutating(verb: "DELETE"))
        #expect(!res.proposals[0].isDestructive)
        #expect(res.proposals[0].status == .pending)
        #expect(res.proposals[0].estimatedAffectedRows == 42)
        let ranSQLs = await conn.executedSQLs
        #expect(ranSQLs.count == 2) // Original SELECT + impact SELECT COUNT(*); DELETE was never executed.
        #expect(ranSQLs.allSatisfy { $0.uppercased().hasPrefix("SELECT") })

        // Test 2: run_readonly_query blocks mutating SQL directly
        let writeBlock = await toolbox.execute(
            toolName: "run_readonly_query",
            argumentsJSON: #"{"sql":"DROP TABLE orders;"}"#
        )
        #expect(!writeBlock.step.succeeded)
        #expect(writeBlock.step.rawOutput.contains("Blocked"))

        // Test 3: Schema Only mode blocks row queries while permitting describe_table
        let schemaCtx = AgentRuntimeContext(
            dialectKind: .sqlite,
            databaseName: "main",
            activeDatabases: ["main"],
            mode: .schemaOnly
        )
        let schemaToolbox = DatabaseAgentToolbox(context: schemaCtx) { _ in conn }
        let blockedQuery = await schemaToolbox.execute(
            toolName: "run_readonly_query",
            argumentsJSON: #"{"sql":"SELECT * FROM orders;"}"#
        )
        #expect(!blockedQuery.step.succeeded)
        let allowedDescribe = await schemaToolbox.execute(
            toolName: "describe_table",
            argumentsJSON: #"{"table":"orders"}"#
        )
        #expect(allowedDescribe.step.succeeded)
        #expect(allowedDescribe.step.rawOutput.contains("total_cents"))
    }

    @Test("AgentRunner falls back to JSON action mode on HTTP 400 tool error")
    func agentRunnerJSONFallback() async throws {
        let conn = MockAgentDatabaseConnection()
        let ctx = AgentRuntimeContext(
            dialectKind: .sqlite,
            databaseName: "main",
            activeDatabases: ["main"],
            mode: .readOnlyExplore
        )
        let toolbox = DatabaseAgentToolbox(context: ctx) { _ in conn }
        let transport = FallbackMockTransport()
        let runner = AgentRunner(transport: transport)

        let res = try await runner.run(
            prompt: "List all tables",
            context: ctx,
            toolbox: toolbox,
            config: AIConfiguration(),
            apiKey: nil
        )
        #expect(res.toolSteps.count == 1)
        #expect(res.toolSteps[0].toolName == "list_tables")
        #expect(res.answer.contains("orders"))
    }

    @Test("Supports multiple custom model profiles, legacy migration, and URL normalization")
    func customModelProfilesAndNormalization() throws {
        // Legacy single-config JSON migration
        let legacyJSON = """
        {
          "preset": "OpenAI-Compatible",
          "endpointURL": "https://api.example.com/v1/chat/completions",
          "model": "custom-sql-70b"
        }
        """
        var decoded = try JSONDecoder().decode(AIConfiguration.self, from: Data(legacyJSON.utf8))
        #expect(decoded.profiles.count == 1)
        #expect(decoded.activeProfile.model == "custom-sql-70b")

        // Add custom Anthropic and custom OpenAI models & switch active profile
        let customAnthropic = AIModelProfile(
            name: "Claude Custom",
            preset: .anthropic,
            protocolKind: .anthropicMessages,
            endpointURL: "https://api.anthropic.com",
            model: "claude-3-7-sonnet-latest",
            temperature: 0.2,
            maxSteps: 10,
            supportsNativeTools: true,
            customHeaders: ["X-Proxy": "internal"]
        )
        decoded.upsertProfile(customAnthropic, select: true)
        #expect(decoded.profiles.count == 2)
        #expect(decoded.activeProfile.model == "claude-3-7-sonnet-latest")
        #expect(decoded.activeProfile.protocolKind == .anthropicMessages)

        // Endpoint URL normalization
        #expect(
            AIEndpointHelper.normalizeCompletionURL("http://localhost:11434", protocolKind: .openAIChatCompletions)?.absoluteString
            == "http://localhost:11434/v1/chat/completions"
        )
        #expect(
            AIEndpointHelper.normalizeCompletionURL("https://api.deepseek.com/v1", protocolKind: .openAIChatCompletions)?.absoluteString
            == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            AIEndpointHelper.normalizeCompletionURL("https://api.anthropic.com", protocolKind: .anthropicMessages)?.absoluteString
            == "https://api.anthropic.com/v1/messages"
        )
    }

    @Test("Anthropic adapter encodes tool_result and decodes tool_use responses")
    func anthropicToolUseCodec() throws {
        let req = AgentChatRequest(
            model: "claude-3-7-sonnet-latest",
            messages: [
                AgentWireMessage(role: "system", content: "You are a DBA."),
                AgentWireMessage(role: "user", content: "List tables"),
                AgentWireMessage(role: "assistant", content: nil, toolCalls: [
                    AgentWireToolCall(id: "tu_1", function: .init(name: "list_tables", arguments: #"{"filter":"ord"}"#))
                ]),
                AgentWireMessage(role: "tool", content: "main.orders", toolCallId: "tu_1")
            ],
            tools: DatabaseAgentToolbox.toolDefinitions,
            temperature: 0.1
        )
        let encoded = try URLSessionAgentTransport.encodeAnthropicRequest(from: req)
        let payload = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(payload["system"] as? String == "You are a DBA.")
        let msgs = try #require(payload["messages"] as? [[String: Any]])
        #expect(msgs.count == 3)
        #expect(msgs[2]["role"] as? String == "user")

        let respJSON = """
        {
          "content": [
            {"type": "text", "text": "Checking table."},
            {"type": "tool_use", "id": "tu_2", "name": "describe_table", "input": {"table": "orders"}}
          ]
        }
        """
        let choice = try URLSessionAgentTransport.decodeAnthropicChoice(from: Data(respJSON.utf8))
        #expect(choice.content == "Checking table.")
        #expect(choice.toolCalls.count == 1)
        #expect(choice.toolCalls[0].function.name == "describe_table")
        #expect(choice.toolCalls[0].function.arguments.contains("orders"))
    }

    @Test("Omits unsupported temperature for copilot/auto and reasoning models")
    func omitsTemperatureWhenNilOrAutoModel() throws {
        #expect(URLSessionAgentTransport.shouldOmitTemperatureProactively(model: "copilot/auto"))
        #expect(URLSessionAgentTransport.shouldOmitTemperatureProactively(model: "o3-mini"))
        #expect(URLSessionAgentTransport.shouldOmitTemperatureProactively(model: "gpt-5"))
        #expect(!URLSessionAgentTransport.shouldOmitTemperatureProactively(model: "gpt-4o"))

        let req = AgentChatRequest(
            model: "copilot/auto",
            messages: [AgentWireMessage(role: "user", content: "SELECT 1")],
            tools: nil,
            temperature: nil
        )
        let encoded = try JSONEncoder().encode(req)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["temperature"] == nil)

        let anthEncoded = try URLSessionAgentTransport.encodeAnthropicRequest(from: req)
        let anthJson = try #require(try JSONSerialization.jsonObject(with: anthEncoded) as? [String: Any])
        #expect(anthJson["temperature"] == nil)
    }

    @Test("SemanticRecallEngine injects relevant business terms and saved SQL examples")
    func semanticRecallRanksMatches() throws {
        let glossary = [
            SemanticGlossaryEntry(term: "卡住的订单", definition: "超过10分钟未处理的订单", sqlHint: "status IN ('pending','processing')"),
            SemanticGlossaryEntry(term: "活跃用户", definition: "30天内登录", sqlHint: "last_login_at >= NOW() - INTERVAL 30 DAY")
        ]
        let saved = [
            SavedQuery(name: "排查卡住订单", sql: "SELECT * FROM orders WHERE status = 'pending';"),
            SavedQuery(name: "用户留存率", sql: "SELECT COUNT(*) FROM users;")
        ]
        let block = SemanticRecallEngine.buildSemanticContextBlock(
            question: "查一下系统里卡住的订单",
            glossary: glossary,
            savedQueries: saved,
            connectionID: nil
        )
        #expect(block.contains("卡住的订单"))
        #expect(block.contains("status IN ('pending','processing')"))
        #expect(block.contains("排查卡住订单"))
    }
}

private actor ScriptedAgentTransport: AgentChatTransport {
    private var queue: [AgentChatChoice]

    init(choices: [AgentChatChoice]) {
        self.queue = choices
    }

    func complete(request: AgentChatRequest, profile: AIModelProfile, apiKey: String?) async throws -> AgentChatChoice {
        guard !queue.isEmpty else { return AgentChatChoice(content: "Done") }
        return queue.removeFirst()
    }
}

private actor FallbackMockTransport: AgentChatTransport {
    private var step = 0

    func complete(request: AgentChatRequest, profile: AIModelProfile, apiKey: String?) async throws -> AgentChatChoice {
        if request.tools != nil {
            throw AIServiceError.httpError(statusCode: 400, body: "This model does not support tools")
        }
        step += 1
        if step == 1 {
            return AgentChatChoice(content: #"{"tool": "list_tables", "arguments": {}}"#)
        }
        return AgentChatChoice(content: "Available table: orders")
    }
}

private actor MockAgentDatabaseConnection: DatabaseConnection {
    let profile = ConnectionProfile(name: "Mock", kind: .sqlite, filePath: ":memory:")
    let dialect: any SQLDialect = MockAgentDialect()
    var executedSQLs: [String] = []

    func testConnection() async throws {}
    func listDatabases() async throws -> [String] { ["main"] }
    func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        [DatabaseObjectSummary(schema: "main", name: "orders", kind: .table, rowCountEstimate: 42)]
    }
    func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        [TableMetadataSummary(database: "main", schema: "main", name: "orders", kind: .table, engine: "SQLite", rowCountEstimate: 42, columnCount: 2)]
    }
    func describeTable(database: String?, table: String) async throws -> TableStructure {
        TableStructure(
            schema: "main",
            name: table,
            columns: [
                ColumnMetadata(name: "id", declaredType: "INTEGER", isNullable: false, isPrimaryKey: true),
                ColumnMetadata(name: "total_cents", declaredType: "INTEGER", isNullable: false)
            ]
        )
    }
    func fetchTableData(database: String?, table: String, page: PageRequest, sort: TableSortOrder?, filter: TableFilter?) async throws -> QueryResult {
        QueryResult(columns: [], rows: [])
    }
    func execute(sql: String) async throws -> QueryResult {
        executedSQLs.append(sql)
        return QueryResult(
            columns: [ColumnMetadata(name: "cnt", declaredType: "INTEGER")],
            rows: [[.integer(42)]],
            executionTimeMs: 1.5,
            executedSQL: sql
        )
    }
    func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int { 0 }
    func cancelCurrentQuery() async {}
    func close() async {}
}

private struct MockAgentDialect: SQLDialect {
    let kind: DatabaseKind = .sqlite
    func quoteIdentifier(_ identifier: String) -> String { "\"\(identifier)\"" }
    func qualifiedTableName(table: String, schema: String?) -> String { quoteIdentifier(table) }
    func formatLiteral(_ value: CellValue) -> String { value.displayText }
    func buildSelectQuery(table: String, schema: String?, filter: TableFilter?, sort: TableSortOrder?, page: PageRequest) -> String { "" }
    func buildCountQuery(table: String, schema: String?, filter: TableFilter?) -> String { "" }
}
