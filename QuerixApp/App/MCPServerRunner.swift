import Foundation
import QuerixCore
import DriverSQLite
import DriverPostgres
import DriverMySQL
import DriverRedis
import DriverDuckDB
import DriverClickHouse
import DriverMongoDB
import SecurityStore

/// Headless stdio MCP Server (JSON-RPC 2.0 / Model Context Protocol 2024-11-05)
/// allowing external agents (Antigravity, Claude Code, Cursor) to query saved Querix connections safely.
enum MCPServerRunner {
    static func runBlocking() {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await runLoop()
            semaphore.signal()
        }
        semaphore.wait()
    }

    private static func runLoop() async {
        let profileStore = ProfileStore()
        let secretStore = VaultSecretStore()
        let loadedProfiles: [ConnectionProfile]
        do {
            loadedProfiles = try await profileStore.loadProfiles()
        } catch {
            AppLogger.shared.error("MCPServer", "Failed to load saved connection profiles: \(error.localizedDescription)")
            loadedProfiles = []
        }
        let requestedProfileID = ProcessInfo.processInfo.environment["QUERIX_MCP_PROFILE_ID"]
        let profiles: [ConnectionProfile]
        if let requestedProfileID {
            if let profileID = UUID(uuidString: requestedProfileID) {
                profiles = loadedProfiles.filter { $0.id == profileID }
            } else {
                profiles = []
            }
        } else {
            profiles = loadedProfiles
        }
        let schemaOnly = ProcessInfo.processInfo.environment["QUERIX_MCP_SCHEMA_ONLY"] == "1"
        let maskingRules: [DataMaskingRule]
        do {
            maskingRules = try await profileStore.loadMaskingRules()
        } catch {
            AppLogger.shared.warning("MCPServer", "Failed to load masking rules; using defaults: \(error.localizedDescription)")
            maskingRules = DataMaskingEngine.defaultRules
        }
        AppLogger.shared.info(
            "MCPServer",
            "MCP stdio server started (profiles=\(profiles.count), profileScoped=\(requestedProfileID != nil), schemaOnly=\(schemaOnly))"
        )

        let stdinHandle = FileHandle.standardInput
        var pendingBuffer = Data()

        while let lineData = readLineData(from: stdinHandle, buffer: &pendingBuffer) {
            if lineData.isEmpty { continue }
            guard let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                AppLogger.shared.warning("MCPServer", "Ignored malformed JSON-RPC input (bytes=\(lineData.count))")
                continue
            }
            let id = json["id"]
            let method = json["method"] as? String ?? ""
            let params = json["params"] as? [String: Any] ?? [:]

            if method == "notifications/initialized" {
                continue
            }

            let responsePayload: [String: Any]
            switch method {
            case "initialize":
                AppLogger.shared.info("MCPServer", "MCP client initialized (protocol=2024-11-05)")
                responsePayload = [
                    "jsonrpc": "2.0",
                    "id": id ?? NSNull(),
                    "result": [
                        "protocolVersion": "2024-11-05",
                        "capabilities": ["tools": [:]],
                        "serverInfo": ["name": "Querix", "version": "1.0.0"]
                    ]
                ]

            case "tools/list":
                AppLogger.shared.debug("MCPServer", "MCP tools listed (schemaOnly=\(schemaOnly))")
                responsePayload = [
                    "jsonrpc": "2.0",
                    "id": id ?? NSNull(),
                    "result": [
                        "tools": toolSchemas(schemaOnly: schemaOnly)
                    ]
                ]

            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let startedAt = Date()
                AppLogger.shared.info("MCPServer", "Tool call started (name=\(name), argumentCount=\(args.count))")
                let toolOutput = await handleToolCall(
                    name: name,
                    args: args,
                    profiles: profiles,
                    secretStore: secretStore,
                    maskingRules: maskingRules,
                    schemaOnly: schemaOnly
                )
                let durationMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
                if toolOutput.isError {
                    AppLogger.shared.error(
                        "MCPServer",
                        "Tool call failed (name=\(name), durationMs=\(durationMs)): \(toolOutput.text.prefix(800))"
                    )
                } else {
                    AppLogger.shared.info(
                        "MCPServer",
                        "Tool call completed (name=\(name), durationMs=\(durationMs), responseChars=\(toolOutput.text.count))"
                    )
                }
                responsePayload = [
                    "jsonrpc": "2.0",
                    "id": id ?? NSNull(),
                    "result": [
                        "content": [["type": "text", "text": toolOutput.text]],
                        "isError": toolOutput.isError
                    ]
                ]

            default:
                if id == nil { continue }
                AppLogger.shared.warning("MCPServer", "Unsupported MCP method: \(method)")
                responsePayload = [
                    "jsonrpc": "2.0",
                    "id": id!,
                    "error": ["code": -32601, "message": "Method not found: \(method)"]
                ]
            }

            if let outData = try? JSONSerialization.data(withJSONObject: responsePayload),
               var outStr = String(data: outData, encoding: .utf8) {
                outStr.append("\n")
                FileHandle.standardOutput.write(Data(outStr.utf8))
            }
        }
        AppLogger.shared.info("MCPServer", "MCP stdio input closed; server stopping")
    }

    private static func handleToolCall(
        name: String,
        args: [String: Any],
        profiles: [ConnectionProfile],
        secretStore: VaultSecretStore,
        maskingRules: [DataMaskingRule],
        schemaOnly: Bool
    ) async -> (text: String, isError: Bool) {
        switch name {
        case "list_connections":
            let rows = profiles.map { p in
                "- \(p.name) [\(p.kind.displayName) · \(p.environment.shortTag)] readOnly=\(p.isReadOnly) target=\(p.subtitle)"
            }
            return (rows.isEmpty ? "No saved Querix connections." : rows.joined(separator: "\n"), false)

        case "list_tables":
            guard let profile = resolveProfile(args: args, profiles: profiles) else {
                return ("Connection profile not found. Pass `connection` name or inspect `list_connections`.", true)
            }
            do {
                let conn = try await connectReadOnly(profile: profile, secretStore: secretStore)
                defer { Task { await conn.close() } }
                let objs = try await conn.listObjects(database: args["database"] as? String)
                let lines = objs.filter { $0.kind == .table || $0.kind == .view }.map { "\($0.kind.rawValue): \($0.name)" }
                return (lines.joined(separator: "\n"), false)
            } catch {
                return ("Error: \(error.localizedDescription)", true)
            }

        case "describe_table":
            guard let profile = resolveProfile(args: args, profiles: profiles),
                  let table = args["table"] as? String, !table.isEmpty else {
                return ("Both `connection` and `table` arguments are required.", true)
            }
            do {
                let conn = try await connectReadOnly(profile: profile, secretStore: secretStore)
                defer { Task { await conn.close() } }
                let st = try await conn.describeTable(database: args["database"] as? String, table: table)
                let cols = st.columns.map { "- \($0.name): \($0.declaredType)\($0.isPrimaryKey ? " PK" : "")\($0.isNullable ? "" : " NOT NULL")" }
                return ("Table \(table):\n" + cols.joined(separator: "\n"), false)
            } catch {
                return ("Error: \(error.localizedDescription)", true)
            }

        case "run_readonly_query":
            guard !schemaOnly else {
                return ("Blocked: Schema Only mode allows metadata tools but not row queries.", true)
            }
            guard let profile = resolveProfile(args: args, profiles: profiles),
                  let sql = args["sql"] as? String, !sql.isEmpty else {
                return ("Both `connection` and `sql` arguments are required.", true)
            }
            let stmts = SQLStatementSplitter.split(sql)
            guard stmts.count == 1, !SQLSafetyAnalyzer.analyze(stmts[0]).isMutating else {
                return ("Blocked: Querix MCP only allows single read-only queries (SELECT/WITH/SHOW/EXPLAIN).", true)
            }
            do {
                let conn = try await connectReadOnly(profile: profile, secretStore: secretStore)
                defer { Task { await conn.close() } }
                let safeSQL = SQLSmartLimitAndTemplates.applyDefaultRowLimitIfNeeded(sql: stmts[0], defaultLimit: 200, kind: profile.kind).sql
                let res = try await conn.execute(sql: safeSQL)
                let masked = DataMaskingEngine.mask(result: res, rules: maskingRules)
                let md = ResultExporter.exportMarkdown(result: masked)
                return (md.isEmpty ? "0 rows returned." : md, false)
            } catch {
                return ("SQL Error: \(error.localizedDescription)", true)
            }

        default:
            return ("Unknown tool '\(name)'.", true)
        }
    }

    private static func resolveProfile(args: [String: Any], profiles: [ConnectionProfile]) -> ConnectionProfile? {
        if let name = (args["connection"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return profiles.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                ?? profiles.first { $0.name.lowercased().contains(name.lowercased()) }
        }
        return profiles.first
    }

    private static func connectReadOnly(profile: ConnectionProfile, secretStore: VaultSecretStore) async throws -> any DatabaseConnection {
        var roProfile = profile
        roProfile.isReadOnly = true
        let pwd = try? secretStore.getSecret(forKey: profile.id.uuidString)
        let sshSecret = try? secretStore.getSecret(forKey: "ssh:\(profile.id.uuidString)")
        let driver: any DatabaseDriver
        switch profile.kind {
        case .sqlite: driver = SQLiteDriver()
        case .postgresql: driver = PostgresDriver()
        case .mysql: driver = MySQLDriver()
        case .redis: driver = RedisDriver()
        case .duckdb: driver = DuckDBDriver()
        case .clickhouse: driver = ClickHouseDriver()
        case .mongodb: driver = MongoDriver()
        }
        return try await driver.connect(profile: roProfile, password: pwd, sshSecret: sshSecret)
    }

    private static func toolSchemas(schemaOnly: Bool) -> [[String: Any]] {
        let schemas: [[String: Any]] = [
            [
                "name": "list_connections",
                "description": "List saved Querix database connections (read-only enforced).",
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "list_tables",
                "description": "List tables and views in a saved Querix connection.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "connection": ["type": "string", "description": "Connection name"],
                        "database": ["type": "string", "description": "Optional database name"]
                    ]
                ]
            ],
            [
                "name": "describe_table",
                "description": "Describe columns and types of a table.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "connection": ["type": "string", "description": "Connection name"],
                        "table": ["type": "string", "description": "Table name"],
                        "database": ["type": "string", "description": "Optional database name"]
                    ],
                    "required": ["table"]
                ]
            ],
            [
                "name": "run_readonly_query",
                "description": "Run a read-only SQL query with automatic row limit (200) and sensitive column masking.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "connection": ["type": "string", "description": "Connection name"],
                        "sql": ["type": "string", "description": "Read-only SQL query"],
                        "database": ["type": "string", "description": "Optional database name"]
                    ],
                    "required": ["sql"]
                ]
            ]
        ]
        return schemaOnly ? schemas.filter { ($0["name"] as? String) != "run_readonly_query" } : schemas
    }

    private static func readLineData(from handle: FileHandle, buffer: inout Data) -> Data? {
        while true {
            if let nlIndex = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<nlIndex])
                let after = buffer.index(after: nlIndex)
                if after < buffer.endIndex {
                    buffer = Data(buffer[after...])
                } else {
                    buffer.removeAll(keepingCapacity: true)
                }
                return line
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                guard !buffer.isEmpty else { return nil }
                let remaining = buffer
                buffer.removeAll()
                return remaining
            }
            buffer.append(chunk)
        }
    }
}
