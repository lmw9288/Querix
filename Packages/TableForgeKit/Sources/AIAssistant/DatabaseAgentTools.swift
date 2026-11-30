import Foundation
import TableForgeCore

public struct DatabaseToolExecutionOutput: Sendable {
    public let step: AgentToolStep
    public let queryPreview: QueryResult?
    public let proposal: AgentMutationProposal?
    public let executedSQLForReuse: String?
}

public struct DatabaseAgentToolbox: Sendable {
    private let context: AgentRuntimeContext
    private let connectionResolver: @Sendable (String?) async -> (any DatabaseConnection)?

    public init(
        context: AgentRuntimeContext,
        connectionResolver: @escaping @Sendable (String?) async -> (any DatabaseConnection)?
    ) {
        self.context = context
        self.connectionResolver = connectionResolver
    }

    public static var toolDefinitions: [AgentToolDefinitionPayload] {
        [
            AgentToolDefinitionPayload(
                name: "list_tables",
                description: "List tables and views in the database (optionally filtered by database name and substring keyword), including estimated row counts and comments.",
                parameters: JSONSchemaObject(
                    properties: [
                        "database": .init(type: "string", description: "Optional database/schema name when multiple databases are mounted."),
                        "filter": .init(type: "string", description: "Optional case-insensitive substring to filter table names.")
                    ],
                    required: []
                )
            ),
            AgentToolDefinitionPayload(
                name: "describe_table",
                description: "Inspect columns, data types, primary keys, indexes, foreign keys, and DDL for a specific table.",
                parameters: JSONSchemaObject(
                    properties: [
                        "table": .init(type: "string", description: "Exact table or view name to inspect."),
                        "database": .init(type: "string", description: "Optional target database name.")
                    ],
                    required: ["table"]
                )
            ),
            AgentToolDefinitionPayload(
                name: "run_readonly_query",
                description: "Execute a single read-only SQL statement (SELECT, WITH, SHOW, PRAGMA) to inspect data or verify a query. Mutating SQL is blocked.",
                parameters: JSONSchemaObject(
                    properties: [
                        "sql": .init(type: "string", description: "Read-only SQL statement to run."),
                        "database": .init(type: "string", description: "Optional target database name."),
                        "limit": .init(type: "integer", description: "Maximum sample rows to return to the model (default 30, max 50).")
                    ],
                    required: ["sql"]
                )
            ),
            AgentToolDefinitionPayload(
                name: "explain_query",
                description: "Inspect the query execution plan (EXPLAIN / EXPLAIN QUERY PLAN) for a read-only SELECT/WITH statement.",
                parameters: JSONSchemaObject(
                    properties: [
                        "sql": .init(type: "string", description: "Read-only SQL statement to explain."),
                        "database": .init(type: "string", description: "Optional target database name.")
                    ],
                    required: ["sql"]
                )
            ),
            AgentToolDefinitionPayload(
                name: "propose_mutation",
                description: "Propose an INSERT, UPDATE, DELETE, ALTER, or CREATE statement for human review. Never executes automatically; renders an approval card for the user.",
                parameters: JSONSchemaObject(
                    properties: [
                        "sql": .init(type: "string", description: "Full SQL statement(s) to propose."),
                        "reason": .init(type: "string", description: "Concise explanation of what the change does and why."),
                        "database": .init(type: "string", description: "Optional target database name.")
                    ],
                    required: ["sql", "reason"]
                )
            )
        ]
    }

    public func execute(toolName: String, argumentsJSON: String) async -> DatabaseToolExecutionOutput {
        let start = DispatchTime.now()
        let args = parseArguments(argumentsJSON)
        let summaryText = Self.formatArgsSummary(toolName: toolName, args: args)

        func finish(
            output: String,
            outputSummary: String,
            succeeded: Bool,
            sqlExecuted: String? = nil,
            preview: QueryResult? = nil,
            proposal: AgentMutationProposal? = nil,
            reuseSQL: String? = nil
        ) -> DatabaseToolExecutionOutput {
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
            let step = AgentToolStep(
                toolName: toolName,
                argumentsSummary: summaryText,
                sqlExecuted: sqlExecuted,
                outputSummary: outputSummary,
                rawOutput: output,
                durationMs: elapsedMs,
                succeeded: succeeded
            )
            return DatabaseToolExecutionOutput(
                step: step,
                queryPreview: preview,
                proposal: proposal,
                executedSQLForReuse: reuseSQL
            )
        }

        switch toolName {
        case "list_tables":
            let requestedDB = stringArg(args["database"])
            let filter = stringArg(args["filter"])?.lowercased()
            let targetDBs: [String?] = {
                if let requestedDB, !requestedDB.isEmpty { return [requestedDB] }
                if !context.activeDatabases.isEmpty { return context.activeDatabases.map { Optional($0) } }
                return [context.databaseName]
            }()

            var lines: [String] = []
            var count = 0
            for db in targetDBs {
                guard let conn = await connectionResolver(db) else { continue }
                do {
                    let meta = try await conn.listTableMetadata(database: db)
                    let filtered = meta.filter { item in
                        guard let filter, !filter.isEmpty else { return true }
                        return item.name.lowercased().contains(filter)
                            || (item.comment?.lowercased().contains(filter) ?? false)
                    }
                    for item in filtered.prefix(120) {
                        count += 1
                        let dbLabel = item.database ?? db ?? "main"
                        var desc = "\(dbLabel).\(item.name) [\(item.kind.rawValue)]"
                        if let rows = item.rowCountEstimate { desc += " ~\(rows) rows" }
                        if let cols = item.columnCount { desc += " (\(cols) cols)" }
                        if let comment = item.comment, !comment.isEmpty { desc += " // \(comment)" }
                        lines.append(desc)
                    }
                } catch {
                    return finish(
                        output: "Error listing tables for \(db ?? "default"): \(error.localizedDescription)",
                        outputSummary: "Failed: \(error.localizedDescription)",
                        succeeded: false
                    )
                }
            }
            let body = lines.isEmpty ? "No matching tables found." : lines.joined(separator: "\n")
            return finish(
                output: body,
                outputSummary: "\(count) table(s) listed",
                succeeded: true
            )

        case "describe_table":
            guard let table = stringArg(args["table"]), !table.isEmpty else {
                return finish(output: "Error: 'table' argument is required.", outputSummary: "Missing table name", succeeded: false)
            }
            let db = stringArg(args["database"]) ?? context.databaseName
            guard let conn = await connectionResolver(db) else {
                return finish(output: "Error: No active connection for database '\(db ?? "default")'.", outputSummary: "No connection", succeeded: false)
            }
            do {
                let structure = try await conn.describeTable(database: db, table: table)
                var out: [String] = []
                out.append("Table: \(db.map { "\($0)." } ?? "")\(structure.name)")
                out.append("Columns (\(structure.columns.count)):")
                for col in structure.columns {
                    var attrs: [String] = [col.declaredType.isEmpty ? "ANY" : col.declaredType]
                    if col.isPrimaryKey { attrs.append("PRIMARY KEY") }
                    attrs.append(col.isNullable ? "NULL" : "NOT NULL")
                    if let def = col.defaultValue { attrs.append("DEFAULT \(def)") }
                    out.append("  - \(col.name): \(attrs.joined(separator: " "))")
                }
                if !structure.indexes.isEmpty {
                    out.append("Indexes:")
                    for idx in structure.indexes {
                        out.append("  - \(idx.name)\(idx.isUnique ? " [UNIQUE]" : ""): (\(idx.columns.joined(separator: ", ")))")
                    }
                }
                if !structure.foreignKeys.isEmpty {
                    out.append("Foreign Keys:")
                    for fk in structure.foreignKeys {
                        out.append("  - \(fk.fromColumn) -> \(fk.toTable).\(fk.toColumn) (ON UPDATE \(fk.onUpdate), ON DELETE \(fk.onDelete))")
                    }
                }
                if let ddl = structure.ddl, !ddl.isEmpty {
                    out.append("DDL:\n\(ddl)")
                }
                return finish(
                    output: out.joined(separator: "\n"),
                    outputSummary: "\(structure.columns.count) cols, \(structure.indexes.count) idx, \(structure.foreignKeys.count) fk",
                    succeeded: true
                )
            } catch {
                return finish(
                    output: "Error describing '\(table)': \(error.localizedDescription)",
                    outputSummary: "Describe failed",
                    succeeded: false
                )
            }

        case "run_readonly_query":
            guard context.mode == .readOnlyExplore else {
                return finish(
                    output: "Blocked: Agent is currently in 'Schema Only' mode. Row queries are disabled; answer using schema metadata or ask the user to switch to 'Read-Only Explore'.",
                    outputSummary: "Blocked (Schema Only mode)",
                    succeeded: false
                )
            }
            guard let sql = stringArg(args["sql"])?.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty else {
                return finish(output: "Error: 'sql' argument is required.", outputSummary: "Empty SQL", succeeded: false)
            }
            let statements = SQLStatementSplitter.split(sql)
            guard statements.count == 1, let singleSQL = statements.first else {
                return finish(
                    output: "Blocked: run_readonly_query accepts exactly one SQL statement at a time.",
                    outputSummary: "Blocked (multi-statement)",
                    succeeded: false,
                    sqlExecuted: sql
                )
            }
            let risk = SQLSafetyAnalyzer.analyze(singleSQL)
            guard !risk.isMutating else {
                return finish(
                    output: "Blocked: Write/mutating SQL is not allowed in run_readonly_query. Use 'propose_mutation' to present a confirmation card to the user instead.",
                    outputSummary: "Blocked write SQL",
                    succeeded: false,
                    sqlExecuted: singleSQL
                )
            }

            let db = stringArg(args["database"]) ?? context.databaseName
            guard let conn = await connectionResolver(db) else {
                return finish(output: "Error: No active connection for database '\(db ?? "default")'.", outputSummary: "No connection", succeeded: false)
            }
            let maxModelRows = max(1, min(intArg(args["limit"]) ?? 30, 50))
            do {
                if context.dialectKind == .mysql, let db, !db.isEmpty {
                    _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
                }
                let result = try await conn.execute(sql: singleSQL)
                let preview = QueryResult(
                    columns: result.columns,
                    rows: Array(result.rows.prefix(100)),
                    totalRowCount: Int64(result.rows.count),
                    affectedRows: result.affectedRows,
                    executionTimeMs: result.executionTimeMs,
                    executedSQL: singleSQL
                )
                let outboundResult = context.maskQueryResultsForLLM
                    ? DataMaskingEngine.mask(result: result, rules: context.maskingRules)
                    : result
                let formatted = formatResultForLLM(outboundResult, maxRows: maxModelRows)
                return finish(
                    output: formatted,
                    outputSummary: "\(result.rows.count) row(s) in \(String(format: "%.1f", result.executionTimeMs)) ms",
                    succeeded: true,
                    sqlExecuted: singleSQL,
                    preview: preview,
                    reuseSQL: singleSQL
                )
            } catch {
                return finish(
                    output: "SQL Error: \(error.localizedDescription)",
                    outputSummary: "Query failed: \(error.localizedDescription)",
                    succeeded: false,
                    sqlExecuted: singleSQL
                )
            }

        case "explain_query":
            guard context.mode == .readOnlyExplore else {
                return finish(
                    output: "Blocked: Agent is currently in 'Schema Only' mode. EXPLAIN execution requires 'Read-Only Explore' mode.",
                    outputSummary: "Blocked (Schema Only mode)",
                    succeeded: false
                )
            }
            guard let sql = stringArg(args["sql"])?.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty else {
                return finish(output: "Error: 'sql' argument is required.", outputSummary: "Empty SQL", succeeded: false)
            }
            let statements = SQLStatementSplitter.split(sql)
            guard let singleSQL = statements.first, !SQLSafetyAnalyzer.analyze(singleSQL).isMutating else {
                return finish(output: "Blocked: Only non-mutating SELECT/WITH statements may be explained.", outputSummary: "Blocked mutating EXPLAIN", succeeded: false)
            }
            let db = stringArg(args["database"]) ?? context.databaseName
            guard let conn = await connectionResolver(db) else {
                return finish(output: "Error: No active connection.", outputSummary: "No connection", succeeded: false)
            }
            let explainSQL: String = {
                let upper = singleSQL.uppercased()
                if upper.hasPrefix("EXPLAIN") { return singleSQL }
                return context.dialectKind == .sqlite ? "EXPLAIN QUERY PLAN \(singleSQL)" : "EXPLAIN \(singleSQL)"
            }()
            do {
                if context.dialectKind == .mysql, let db, !db.isEmpty {
                    _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
                }
                let result = try await conn.execute(sql: explainSQL)
                let formatted = formatResultForLLM(result, maxRows: 50)
                return finish(
                    output: formatted,
                    outputSummary: "Plan: \(result.rows.count) step(s)",
                    succeeded: true,
                    sqlExecuted: explainSQL
                )
            } catch {
                return finish(
                    output: "EXPLAIN Error: \(error.localizedDescription)",
                    outputSummary: "EXPLAIN failed",
                    succeeded: false,
                    sqlExecuted: explainSQL
                )
            }

        case "propose_mutation":
            guard let sql = stringArg(args["sql"])?.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty else {
                return finish(output: "Error: 'sql' argument is required.", outputSummary: "Missing SQL", succeeded: false)
            }
            let reason = stringArg(args["reason"]) ?? "Proposed database change"
            let db = stringArg(args["database"]) ?? context.databaseName
            let stmts = SQLStatementSplitter.split(sql)
            let effectiveStmts = stmts.isEmpty ? [sql] : stmts
            let risk = SQLSafetyAnalyzer.highestRisk(in: effectiveStmts)

            var estimatedAffectedRows: Int64?
            if context.mode == .readOnlyExplore,
               effectiveStmts.count == 1,
               let countSQL = SQLSafetyAnalyzer.buildImpactCountSQL(for: effectiveStmts[0]),
               let conn = await connectionResolver(db) {
                if context.dialectKind == .mysql, let db, !db.isEmpty {
                    _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
                }
                if let countRes = try? await conn.execute(sql: countSQL),
                   let countVal = countRes.rows.first?.first?.int64Value {
                    estimatedAffectedRows = countVal
                }
            }

            let proposal = AgentMutationProposal(
                sql: sql,
                database: db,
                reason: reason,
                risk: risk,
                estimatedAffectedRows: estimatedAffectedRows,
                status: .pending
            )
            var note = context.isConnectionReadOnly
                ? "Proposal recorded (connection is currently Read-Only locked; user must unlock before executing)."
                : "Proposal queued for user approval in UI. Do NOT treat it as executed yet."
            if let est = estimatedAffectedRows {
                note += " Impact preview: estimated \(est) row(s) will be affected."
            }
            let summarySuffix = estimatedAffectedRows.map { " • ~\($0) row(s)" } ?? ""
            return finish(
                output: note,
                outputSummary: "Proposed change (\(proposal.riskLabel)\(summarySuffix))",
                succeeded: true,
                sqlExecuted: sql,
                proposal: proposal,
                reuseSQL: sql
            )

        default:
            return finish(
                output: "Unknown tool '\(toolName)'. Available tools: list_tables, describe_table, run_readonly_query, explain_query, propose_mutation.",
                outputSummary: "Unknown tool",
                succeeded: false
            )
        }
    }

    // MARK: - Parsing & Formatting Helpers

    private func parseArguments(_ jsonString: String) -> [String: Any] {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private func stringArg(_ value: Any?) -> String? {
        if let str = value as? String { return str }
        return nil
    }

    private func intArg(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func formatArgsSummary(toolName: String, args: [String: Any]) -> String {
        switch toolName {
        case "list_tables":
            let db = args["database"] as? String
            let filter = args["filter"] as? String
            return [db.map { "db=\($0)" }, filter.map { "filter=\($0)" }].compactMap { $0 }.joined(separator: ", ")
        case "describe_table":
            return (args["table"] as? String) ?? ""
        case "run_readonly_query", "explain_query":
            let sql = (args["sql"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
            return String(sql.prefix(64))
        case "propose_mutation":
            return (args["reason"] as? String) ?? "Write proposal"
        default:
            return ""
        }
    }

    private func formatResultForLLM(_ result: QueryResult, maxRows: Int) -> String {
        if result.columns.isEmpty {
            return "Statement succeeded. Affected rows: \(result.affectedRows)."
        }
        let colNames = result.columns.map(\.name)
        var lines: [String] = []
        lines.append("Columns: \(colNames.joined(separator: " | "))")
        let slice = result.rows.prefix(maxRows)
        for row in slice {
            let cells = row.map { cell in
                let raw = cell.isNull ? "NULL" : cell.displayText.replacingOccurrences(of: "\n", with: " ")
                return raw.count > 120 ? String(raw.prefix(120)) + "…" : raw
            }
            lines.append(cells.joined(separator: " | "))
        }
        if result.rows.count > maxRows {
            lines.append("... (\(result.rows.count - maxRows) additional row(s) truncated)")
        }
        return lines.joined(separator: "\n")
    }
}
