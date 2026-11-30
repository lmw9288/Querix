import Foundation
import TableForgeCore

public struct DuckDBDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .duckdb
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: false,
        supportsSchemas: true,
        supportsTransactions: true,
        supportsQueryCancellation: true
    )
    public let dialect: any SQLDialect = DuckDBDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .duckdb else {
            throw DatabaseError.invalidConfiguration("Expected DuckDB profile.")
        }
        guard let executable = Self.resolveDuckDBExecutable() else {
            throw DatabaseError.connectionFailed("DuckDB CLI (`duckdb`) was not found. Install it via Homebrew (`brew install duckdb`) to connect DuckDB / Parquet files.")
        }
        let rawPath = (profile.filePath ?? ":memory:").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPath = rawPath.isEmpty ? ":memory:" : (rawPath as NSString).expandingTildeInPath
        return DuckDBConnection(profile: profile, executablePath: executable, filePath: resolvedPath)
    }

    public static func resolveDuckDBExecutable() -> String? {
        let candidates = [
            "/opt/homebrew/bin/duckdb",
            "/usr/local/bin/duckdb",
            "/usr/bin/duckdb"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let full = "\(dir)/duckdb"
            if FileManager.default.isExecutableFile(atPath: full) {
                return full
            }
        }
        return nil
    }
}

public actor DuckDBConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = DuckDBDialect()

    private let executablePath: String
    private let filePath: String
    private var activeProcess: Process?

    init(profile: ConnectionProfile, executablePath: String, filePath: String) {
        self.profile = profile
        self.executablePath = executablePath
        self.filePath = filePath
    }

    private var isAnalyticalDataFile: Bool {
        let lower = filePath.lowercased()
        return lower.hasSuffix(".parquet") || lower.hasSuffix(".csv") || lower.hasSuffix(".json") || lower.hasSuffix(".jsonl")
    }

    private var targetDuckDBDatabaseArg: String {
        isAnalyticalDataFile ? ":memory:" : filePath
    }

    private func preambleSQL() -> String {
        guard isAnalyticalDataFile else { return "" }
        let escaped = filePath.replacingOccurrences(of: "'", with: "''")
        let viewName = dialect.quoteIdentifier(
            URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
        )
        let lower = filePath.lowercased()
        if lower.hasSuffix(".parquet") {
            return "CREATE OR REPLACE TEMP VIEW \(viewName) AS SELECT * FROM read_parquet('\(escaped)');\n"
        } else if lower.hasSuffix(".csv") {
            return "CREATE OR REPLACE TEMP VIEW \(viewName) AS SELECT * FROM read_csv_auto('\(escaped)');\n"
        } else {
            return "CREATE OR REPLACE TEMP VIEW \(viewName) AS SELECT * FROM read_json_auto('\(escaped)');\n"
        }
    }

    public func testConnection() async throws {
        _ = try await runDuckDBJSON(sql: "SELECT 1 AS ok;")
    }

    public func listDatabases() async throws -> [String] {
        ["main"]
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let sql = """
        SELECT table_name, table_type, schema_name
        FROM (
            SELECT table_name, 'table' AS table_type, schema_name FROM duckdb_tables() WHERE NOT internal
            UNION ALL
            SELECT view_name AS table_name, 'view' AS table_type, schema_name FROM duckdb_views() WHERE NOT internal
        )
        ORDER BY table_type, table_name;
        """
        let res = try await runDuckDBJSON(sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 3,
                  let name = row[0].nonEmptyString else { return nil }
            let kind: TableObjectKind = row[1].displayText.lowercased() == "view" ? .view : .table
            return DatabaseObjectSummary(schema: row[2].nonEmptyString ?? "main", name: name, kind: kind)
        }
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let sql = """
        SELECT table_name, schema_name, estimated_size, column_count
        FROM duckdb_tables()
        WHERE NOT internal
        ORDER BY table_name;
        """
        let res = try await runDuckDBJSON(sql: sql)
        var list: [TableMetadataSummary] = res.rows.compactMap { row in
            guard row.count >= 4, let name = row[0].nonEmptyString else { return nil }
            return TableMetadataSummary(
                database: "main",
                schema: row[1].nonEmptyString ?? "main",
                name: name,
                kind: .table,
                engine: "DuckDB",
                rowCountEstimate: row[2].int64Value,
                columnCount: row[3].int64Value.map(Int.init)
            )
        }

        if let viewsRes = try? await runDuckDBJSON(sql: "SELECT view_name, schema_name, column_count FROM duckdb_views() WHERE NOT internal ORDER BY view_name;") {
            for row in viewsRes.rows where row.count >= 3 {
                guard let name = row[0].nonEmptyString else { continue }
                list.append(TableMetadataSummary(
                    database: "main",
                    schema: row[1].nonEmptyString ?? "main",
                    name: name,
                    kind: .view,
                    engine: "DuckDB View",
                    columnCount: row[2].int64Value.map(Int.init)
                ))
            }
        }
        return list
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        let sql = """
        SELECT table_name, column_name, data_type, is_nullable
        FROM duckdb_columns()
        WHERE NOT internal
        ORDER BY table_name, column_index;
        """
        let res = try await runDuckDBJSON(sql: sql)
        var map: [String: [ColumnMetadata]] = [:]
        for row in res.rows where row.count >= 4 {
            guard let tbl = row[0].nonEmptyString, let col = row[1].nonEmptyString else { continue }
            let nullable = row[3].displayText.lowercased() == "true"
            map[tbl, default: []].append(ColumnMetadata(
                name: col,
                declaredType: row[2].displayText,
                isNullable: nullable
            ))
        }
        return map
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let quoted = dialect.quoteIdentifier(table)
        let desc = try await runDuckDBJSON(sql: "DESCRIBE \(quoted);")
        let columns: [ColumnMetadata] = desc.rows.compactMap { row in
            guard row.count >= 4, let name = row[0].nonEmptyString else { return nil }
            let typeName = row[1].displayText
            let nullable = row[2].displayText.uppercased() != "NO"
            let isPK = row[3].displayText.uppercased().contains("PRI")
            let defVal: String? = row.count >= 5 ? row[4].nonEmptyString : nil
            return ColumnMetadata(
                name: name,
                declaredType: typeName,
                isNullable: nullable,
                isPrimaryKey: isPK,
                defaultValue: defVal
            )
        }
        let ddlSQL = """
        SELECT sql FROM duckdb_tables() WHERE table_name = \(dialect.formatLiteral(.text(table)))
        UNION ALL
        SELECT sql FROM duckdb_views() WHERE view_name = \(dialect.formatLiteral(.text(table)))
        LIMIT 1;
        """
        let ddlRes = try? await runDuckDBJSON(sql: ddlSQL)
        let ddl = ddlRes?.rows.first?.first?.nonEmptyString
        return TableStructure(schema: "main", name: table, columns: columns, ddl: ddl)
    }

    public func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sort: TableSortOrder?,
        filter: TableFilter?
    ) async throws -> QueryResult {
        try await fetchTableData(
            database: database,
            table: table,
            page: page,
            sorts: sort.map { [$0] } ?? [],
            filterSpec: TableFilterSpec(legacyFilter: filter)
        )
    }

    public func execute(sql: String) async throws -> QueryResult {
        if profile.isReadOnly && SQLSafetyAnalyzer.analyze(sql).isMutating {
            throw DatabaseError.readOnlyConnection
        }
        return try await runDuckDBJSON(sql: sql)
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        guard !statements.isEmpty else { return 0 }
        if profile.isReadOnly {
            for stmt in statements where SQLSafetyAnalyzer.analyze(stmt).isMutating {
                throw DatabaseError.readOnlyConnection
            }
        }
        let wrapped: String
        if inTransaction {
            wrapped = "BEGIN TRANSACTION;\n" + statements.joined(separator: "\n") + "\nCOMMIT;"
        } else {
            wrapped = statements.joined(separator: "\n")
        }
        _ = try await runDuckDBJSON(sql: wrapped)
        return statements.count
    }

    public func cancelCurrentQuery() async {
        activeProcess?.terminate()
    }

    public func close() async {
        activeProcess?.terminate()
        activeProcess = nil
    }

    private func runDuckDBJSON(sql: String) async throws -> QueryResult {
        let start = CFAbsoluteTimeGetCurrent()
        let fullSQL = preambleSQL() + sql
        let execPath = executablePath
        let dbArg = targetDuckDBDatabaseArg
        let readOnly = profile.isReadOnly && !isAnalyticalDataFile

        let (stdoutData, stderrData, status): (Data, Data, Int32) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: execPath)
                var args = [dbArg, "-json", "-c", fullSQL]
                if readOnly {
                    args.insert("-readonly", at: 1)
                }
                proc.arguments = args

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let err = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    continuation.resume(returning: (out, err, proc.terminationStatus))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        guard status == 0 else {
            let errText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DatabaseError.queryFailed(errText?.isEmpty == false ? errText! : "DuckDB exited with status \(status).")
        }

        let rawOut = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawOut.isEmpty {
            return QueryResult(columns: [], rows: [], executionTimeMs: elapsed, executedSQL: sql)
        }
        guard let data = rawOut.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return QueryResult(
                columns: [ColumnMetadata(name: "output", declaredType: "TEXT")],
                rows: [[.text(rawOut)]],
                executionTimeMs: elapsed,
                executedSQL: sql
            )
        }

        guard let first = array.first else {
            return QueryResult(columns: [], rows: [], executionTimeMs: elapsed, executedSQL: sql)
        }
        let colNames = first.keys.sorted()
        let cols = colNames.map { ColumnMetadata(name: $0) }
        let rows: [[CellValue]] = array.map { dict in
            colNames.map { key in
                Self.jsonToCell(dict[key])
            }
        }
        return QueryResult(columns: cols, rows: rows, executionTimeMs: elapsed, executedSQL: sql)
    }

    private static func jsonToCell(_ raw: Any?) -> CellValue {
        guard let raw, !(raw is NSNull) else { return .null }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .boolean(num.boolValue)
            }
            let doubleVal = num.doubleValue
            if floor(doubleVal) == doubleVal && doubleVal >= Double(Int64.min) && doubleVal <= Double(Int64.max) {
                return .integer(num.int64Value)
            }
            return .real(doubleVal)
        }
        if let s = raw as? String {
            return .text(s)
        }
        if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return .text(str)
        }
        return .text(String(describing: raw))
    }
}
