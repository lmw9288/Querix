import Foundation
import TableForgeCore

public struct ClickHouseDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .clickhouse
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: true,
        supportsSchemas: true,
        supportsTransactions: false,
        supportsQueryCancellation: true
    )
    public let dialect: any SQLDialect = ClickHouseDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password, sshSecret: nil)
    }

    public func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .clickhouse else {
            throw DatabaseError.invalidConfiguration("Expected ClickHouse profile.")
        }
        let host = (profile.host ?? "localhost").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw DatabaseError.invalidConfiguration("ClickHouse host cannot be empty.")
        }
        let port = profile.port ?? DatabaseKind.clickhouse.defaultPort ?? 8123

        var tunnel: SSHTunnel?
        let connectHost: String
        let connectPort: Int
        if let sshConfig = profile.sshTunnel, sshConfig.isEnabled {
            let opened = try await SSHTunnel.open(
                config: sshConfig,
                remoteHost: host,
                remotePort: port,
                secret: sshSecret
            )
            tunnel = opened
            connectHost = "127.0.0.1"
            connectPort = opened.localPort
        } else {
            connectHost = host
            connectPort = port
        }

        let conn = ClickHouseConnection(
            profile: profile,
            connectHost: connectHost,
            connectPort: connectPort,
            password: password,
            tunnel: tunnel
        )
        do {
            try await conn.testConnection()
            return conn
        } catch {
            if let tunnel { await tunnel.close() }
            throw DatabaseError.connectionFailed(error.localizedDescription)
        }
    }
}

public actor ClickHouseConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = ClickHouseDialect()

    private let connectHost: String
    private let connectPort: Int
    private let password: String?
    private var tunnel: SSHTunnel?
    private var currentQueryID: String?

    init(
        profile: ConnectionProfile,
        connectHost: String,
        connectPort: Int,
        password: String?,
        tunnel: SSHTunnel?
    ) {
        self.profile = profile
        self.connectHost = connectHost
        self.connectPort = connectPort
        self.password = password
        self.tunnel = tunnel
    }

    public func testConnection() async throws {
        _ = try await executeHTTP(sql: "SELECT 1 FORMAT JSONCompact")
    }

    public func listDatabases() async throws -> [String] {
        let res = try await execute(sql: "SELECT name FROM system.databases ORDER BY name;")
        return res.rows.compactMap { $0.first?.nonEmptyString }
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let db = database ?? profile.databaseName ?? "default"
        let sql = """
        SELECT name, engine
        FROM system.tables
        WHERE database = \(dialect.formatLiteral(.text(db)))
        ORDER BY name;
        """
        let res = try await execute(sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 2, let name = row[0].nonEmptyString else { return nil }
            let eng = row[1].displayText
            let kind: TableObjectKind = eng.uppercased().contains("VIEW") ? .view : .table
            return DatabaseObjectSummary(schema: db, name: name, kind: kind, detail: eng)
        }
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let db = database ?? profile.databaseName ?? "default"
        let sql = """
        SELECT
            name,
            engine,
            total_rows,
            total_bytes,
            comment
        FROM system.tables
        WHERE database = \(dialect.formatLiteral(.text(db)))
        ORDER BY name;
        """
        let res = try await execute(sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 5, let name = row[0].nonEmptyString else { return nil }
            let eng = row[1].displayText
            let kind: TableObjectKind = eng.uppercased().contains("VIEW") ? .view : .table
            return TableMetadataSummary(
                database: db,
                schema: db,
                name: name,
                kind: kind,
                engine: eng,
                rowCountEstimate: row[2].int64Value,
                dataBytes: row[3].int64Value,
                indexBytes: nil,
                totalBytes: row[3].int64Value,
                comment: row[4].nonEmptyString
            )
        }
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        let db = database ?? profile.databaseName ?? "default"
        let sql = """
        SELECT table, name, type, is_in_primary_key, default_expression
        FROM system.columns
        WHERE database = \(dialect.formatLiteral(.text(db)))
        ORDER BY table, position;
        """
        let res = try await execute(sql: sql)
        var map: [String: [ColumnMetadata]] = [:]
        for row in res.rows where row.count >= 5 {
            guard let tbl = row[0].nonEmptyString, let col = row[1].nonEmptyString else { continue }
            let typeName = row[2].displayText
            let isPK = (row[3].int64Value ?? 0) != 0
            let isNullable = typeName.hasPrefix("Nullable(")
            map[tbl, default: []].append(ColumnMetadata(
                name: col,
                declaredType: typeName,
                isNullable: isNullable,
                isPrimaryKey: isPK,
                defaultValue: row[4].nonEmptyString
            ))
        }
        return map
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let db = database ?? profile.databaseName ?? "default"
        let colsSQL = """
        SELECT name, type, is_in_primary_key, default_expression
        FROM system.columns
        WHERE database = \(dialect.formatLiteral(.text(db)))
          AND table = \(dialect.formatLiteral(.text(table)))
        ORDER BY position;
        """
        let res = try await execute(sql: colsSQL)
        let columns: [ColumnMetadata] = res.rows.compactMap { row in
            guard row.count >= 4, let name = row[0].nonEmptyString else { return nil }
            let typeName = row[1].displayText
            return ColumnMetadata(
                name: name,
                declaredType: typeName,
                isNullable: typeName.hasPrefix("Nullable("),
                isPrimaryKey: (row[2].int64Value ?? 0) != 0,
                defaultValue: row[3].nonEmptyString
            )
        }
        let ddlRes = try? await execute(sql: "SHOW CREATE TABLE \(dialect.qualifiedTableName(table: table, schema: db));")
        let ddl = ddlRes?.rows.first?.first?.nonEmptyString
        return TableStructure(schema: db, name: table, columns: columns, ddl: ddl)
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
        return try await executeHTTP(sql: sql)
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        if profile.isReadOnly {
            for stmt in statements where SQLSafetyAnalyzer.analyze(stmt).isMutating {
                throw DatabaseError.readOnlyConnection
            }
        }
        var total = 0
        for stmt in statements {
            let res = try await executeHTTP(sql: stmt)
            total += max(1, res.affectedRows)
        }
        return total
    }

    public func fetchServerMetrics() async throws -> ServerMetricsSample? {
        let sql = "SELECT count() FROM system.processes;"
        let res = try? await execute(sql: sql)
        let active = Int(res?.rows.first?.first?.int64Value ?? 0)
        return ServerMetricsSample(activeSessions: active, waitingSessions: 0, totalSessions: active)
    }

    public func cancelCurrentQuery() async {
        guard let qid = currentQueryID else { return }
        _ = try? await executeHTTP(sql: "KILL QUERY WHERE query_id = '\(qid)' SYNC")
    }

    public func close() async {
        if let tunnel {
            await tunnel.close()
            self.tunnel = nil
        }
    }

    private func executeHTTP(sql: String) async throws -> QueryResult {
        let start = CFAbsoluteTimeGetCurrent()
        let qid = "tf_\(UUID().uuidString.prefix(12))"
        currentQueryID = qid
        defer { currentQueryID = nil }

        let scheme = profile.effectiveSSLMode == .disable ? "http" : "https"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = connectHost
        comps.port = connectPort
        comps.path = "/"
        var queryItems = [
            URLQueryItem(name: "query_id", value: qid)
        ]
        if let db = profile.databaseName, !db.isEmpty {
            queryItems.append(URLQueryItem(name: "database", value: db))
        }
        if profile.isReadOnly {
            queryItems.append(URLQueryItem(name: "readonly", value: "1"))
        }
        if let timeout = profile.queryTimeoutSeconds, timeout > 0 {
            queryItems.append(URLQueryItem(name: "max_execution_time", value: String(timeout)))
        }
        comps.queryItems = queryItems

        guard let url = comps.url else {
            throw DatabaseError.invalidConfiguration("Invalid ClickHouse HTTP URL.")
        }

        let trimmed = sql.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
        let upper = trimmed.uppercased()
        let wantsJSONFormat = (upper.hasPrefix("SELECT ") || upper.hasPrefix("WITH ") || upper.hasPrefix("SHOW ") || upper.hasPrefix("DESCRIBE ") || upper.hasPrefix("EXPLAIN "))
            && !upper.contains(" FORMAT ")
        let payloadSQL = wantsJSONFormat ? "\(trimmed) FORMAT JSONCompact" : trimmed

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = TimeInterval(max(15, (profile.queryTimeoutSeconds ?? 60) + 10))
        req.httpBody = Data(payloadSQL.utf8)
        if let user = profile.username, !user.isEmpty {
            req.setValue(user, forHTTPHeaderField: "X-ClickHouse-User")
        }
        if let password, !password.isEmpty {
            req.setValue(password, forHTTPHeaderField: "X-ClickHouse-Key")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        guard let http = response as? HTTPURLResponse else {
            throw DatabaseError.connectionFailed("Invalid response from ClickHouse HTTP server.")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "HTTP \(http.statusCode)"
            throw DatabaseError.queryFailed(msg)
        }

        guard !data.isEmpty else {
            return QueryResult(columns: [], rows: [], executionTimeMs: elapsed, executedSQL: sql)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let meta = json["meta"] as? [[String: Any]],
           let dataRows = json["data"] as? [[Any]] {
            let cols: [ColumnMetadata] = meta.map { item in
                ColumnMetadata(
                    name: (item["name"] as? String) ?? "col",
                    declaredType: (item["type"] as? String) ?? ""
                )
            }
            let rows: [[CellValue]] = dataRows.map { rawRow in
                rawRow.map { val in Self.convertJSONValue(val) }
            }
            return QueryResult(columns: cols, rows: rows, executionTimeMs: elapsed, executedSQL: sql)
        }

        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            return QueryResult(columns: [], rows: [], executionTimeMs: elapsed, executedSQL: sql)
        }
        return QueryResult(
            columns: [ColumnMetadata(name: "output", declaredType: "String")],
            rows: text.split(separator: "\n").map { [.text(String($0))] },
            executionTimeMs: elapsed,
            executedSQL: sql
        )
    }

    private static func convertJSONValue(_ raw: Any) -> CellValue {
        if raw is NSNull { return .null }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .boolean(num.boolValue)
            }
            let dbl = num.doubleValue
            if floor(dbl) == dbl && dbl >= Double(Int64.min) && dbl <= Double(Int64.max) {
                return .integer(num.int64Value)
            }
            return .real(dbl)
        }
        if let s = raw as? String { return .text(s) }
        if let d = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let str = String(data: d, encoding: .utf8) {
            return .text(str)
        }
        return .text(String(describing: raw))
    }
}
