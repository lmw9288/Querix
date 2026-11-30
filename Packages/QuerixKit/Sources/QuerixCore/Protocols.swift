import Foundation

public enum DatabaseError: Error, LocalizedError, Sendable, Equatable {
    case connectionFailed(String)
    case queryFailed(String)
    case readOnlyConnection
    case cancelled
    case unsupportedFeature(String)
    case invalidConfiguration(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg): return "Connection failed: \(msg)"
        case .queryFailed(let msg): return "Query error: \(msg)"
        case .readOnlyConnection: return "This connection is in read-only mode."
        case .cancelled: return "Query execution was cancelled."
        case .unsupportedFeature(let msg): return "Unsupported feature: \(msg)"
        case .invalidConfiguration(let msg): return "Invalid configuration: \(msg)"
        case .closed: return "Database connection is closed."
        }
    }
}

public struct DriverCapabilities: Sendable, Hashable {
    public var supportsMultipleDatabases: Bool
    public var supportsSchemas: Bool
    public var supportsTransactions: Bool
    public var supportsQueryCancellation: Bool

    public init(
        supportsMultipleDatabases: Bool,
        supportsSchemas: Bool,
        supportsTransactions: Bool,
        supportsQueryCancellation: Bool
    ) {
        self.supportsMultipleDatabases = supportsMultipleDatabases
        self.supportsSchemas = supportsSchemas
        self.supportsTransactions = supportsTransactions
        self.supportsQueryCancellation = supportsQueryCancellation
    }
}

public protocol SQLDialect: Sendable {
    var textCastType: String { get }
    func quoteIdentifier(_ identifier: String) -> String
    func formatLiteral(_ value: CellValue) -> String
    func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String
    func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String
}

public extension SQLDialect {
    var textCastType: String { "TEXT" }

    func qualifiedTableName(table: String, schema: String?) -> String {
        if let schema, !schema.isEmpty {
            return "\(quoteIdentifier(schema)).\(quoteIdentifier(table))"
        }
        return quoteIdentifier(table)
    }

    func buildConditionExpression(_ condition: TableFilterCondition) -> String {
        let col = quoteIdentifier(condition.column)
        switch condition.op {
        case .equals:
            return "\(col) = \(formatLiteral(.text(condition.value)))"
        case .notEquals:
            return "\(col) != \(formatLiteral(.text(condition.value)))"
        case .contains:
            let escaped = condition.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return "CAST(\(col) AS \(textCastType)) LIKE \(formatLiteral(.text("%\(escaped)%"))) ESCAPE '\\'"
        case .startsWith:
            let escaped = condition.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return "CAST(\(col) AS \(textCastType)) LIKE \(formatLiteral(.text("\(escaped)%"))) ESCAPE '\\'"
        case .greaterThan:
            return comparisonExpression(col: col, op: ">", rawValue: condition.value)
        case .greaterOrEqual:
            return comparisonExpression(col: col, op: ">=", rawValue: condition.value)
        case .lessThan:
            return comparisonExpression(col: col, op: "<", rawValue: condition.value)
        case .lessOrEqual:
            return comparisonExpression(col: col, op: "<=", rawValue: condition.value)
        case .isNull:
            return "\(col) IS NULL"
        case .isNotNull:
            return "\(col) IS NOT NULL"
        }
    }

    private func comparisonExpression(col: String, op: String, rawValue: String) -> String {
        if let num = Int64(rawValue) {
            return "\(col) \(op) \(num)"
        }
        if let real = Double(rawValue) {
            return "\(col) \(op) \(real)"
        }
        return "\(col) \(op) \(formatLiteral(.text(rawValue)))"
    }

    func buildWhereClause(_ filter: TableFilter?) -> String {
        guard let filter else { return "" }
        return buildWhereClause(filterSpec: TableFilterSpec(legacyFilter: filter))
    }

    func buildWhereClause(filterSpec: TableFilterSpec) -> String {
        var clauses: [String] = []
        let active = filterSpec.activeConditions
        if !active.isEmpty {
            let exprs = active.map { buildConditionExpression($0) }
            let joined = exprs.joined(separator: " \(filterSpec.combinator.rawValue) ")
            clauses.append(exprs.count > 1 ? "(\(joined))" : joined)
        }
        if let raw = filterSpec.trimmedRawWhere {
            clauses.append("(\(raw))")
        }
        guard !clauses.isEmpty else { return "" }
        return "WHERE " + clauses.joined(separator: " AND ")
    }

    func buildSelectQuery(
        table: String,
        schema: String?,
        filterSpec: TableFilterSpec,
        sorts: [TableSortOrder],
        page: PageRequest
    ) -> String {
        var parts = ["SELECT * FROM \(qualifiedTableName(table: table, schema: schema))"]
        let whereClause = buildWhereClause(filterSpec: filterSpec)
        if !whereClause.isEmpty {
            parts.append(whereClause)
        }
        if !sorts.isEmpty {
            let orderItems = sorts.map { "\(quoteIdentifier($0.column)) \($0.ascending ? "ASC" : "DESC")" }
            parts.append("ORDER BY \(orderItems.joined(separator: ", "))")
        }
        parts.append("LIMIT \(page.limit) OFFSET \(page.offset)")
        return parts.joined(separator: " ")
    }

    func buildCountQuery(
        table: String,
        schema: String?,
        filterSpec: TableFilterSpec
    ) -> String {
        var parts = ["SELECT COUNT(*) FROM \(qualifiedTableName(table: table, schema: schema))"]
        let whereClause = buildWhereClause(filterSpec: filterSpec)
        if !whereClause.isEmpty {
            parts.append(whereClause)
        }
        return parts.joined(separator: " ")
    }
}

public protocol DatabaseConnection: Sendable {
    var profile: ConnectionProfile { get }
    var dialect: any SQLDialect { get }

    func testConnection() async throws
    func listDatabases() async throws -> [String]
    func listObjects(database: String?) async throws -> [DatabaseObjectSummary]
    func listTableMetadata(database: String?) async throws -> [TableMetadataSummary]
    func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]]
    func listAllForeignKeys(database: String?) async throws -> [String: [ForeignKeyMetadata]]
    func describeTable(database: String?, table: String) async throws -> TableStructure
    func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sort: TableSortOrder?,
        filter: TableFilter?
    ) async throws -> QueryResult
    func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sorts: [TableSortOrder],
        filterSpec: TableFilterSpec
    ) async throws -> QueryResult
    func execute(sql: String) async throws -> QueryResult
    func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int
    func beginTransaction() async throws
    func commitTransaction() async throws
    func rollbackTransaction() async throws
    func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String
    func setTriggerEnabled(database: String?, triggerName: String, tableName: String?, enabled: Bool) async throws
    func fetchLockWaits() async throws -> [LockWaitItem]
    func fetchServerMetrics() async throws -> ServerMetricsSample?
    func cancelCurrentQuery() async
    func close() async
}

public extension DatabaseConnection {
    func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let objects = try await listObjects(database: database)
        return objects
            .filter { $0.kind == .table || $0.kind == .view }
            .map { obj in
                TableMetadataSummary(
                    database: database ?? obj.schema,
                    schema: obj.schema,
                    name: obj.name,
                    kind: obj.kind,
                    rowCountEstimate: obj.rowCountEstimate
                )
            }
    }

    func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sorts: [TableSortOrder],
        filterSpec: TableFilterSpec
    ) async throws -> QueryResult {
        let singleFilter: TableFilter? = {
            if let first = filterSpec.activeConditions.first, filterSpec.activeConditions.count == 1, filterSpec.trimmedRawWhere == nil {
                return TableFilter(column: first.column, op: first.op, value: first.value)
            }
            return nil
        }()
        if singleFilter != nil || filterSpec.isEmpty, sorts.count <= 1 {
            return try await fetchTableData(
                database: database,
                table: table,
                page: page,
                sort: sorts.first,
                filter: singleFilter
            )
        }
        let sql = dialect.buildSelectQuery(
            table: table,
            schema: (profile.kind == .mysql) ? database : nil,
            filterSpec: filterSpec,
            sorts: sorts,
            page: page
        )
        let res = try await execute(sql: sql)
        let structure = try? await describeTable(database: database, table: table)
        let pkCols = structure?.columns.filter(\.isPrimaryKey).map(\.name) ?? []
        let countSQL = dialect.buildCountQuery(
            table: table,
            schema: (profile.kind == .mysql) ? database : nil,
            filterSpec: filterSpec
        )
        let count = (try? await execute(sql: countSQL).rows.first?.first?.int64Value) ?? nil
        return QueryResult(
            columns: structure?.columns ?? res.columns,
            rows: res.rows,
            totalRowCount: count,
            affectedRows: res.affectedRows,
            executionTimeMs: res.executionTimeMs,
            executedSQL: sql,
            sourceTable: table,
            primaryKeyColumns: pkCols
        )
    }

    func listAllForeignKeys(database: String?) async throws -> [String: [ForeignKeyMetadata]] {
        [:]
    }

    func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        let objects = try await listObjects(database: database)
        var result: [String: [ColumnMetadata]] = [:]
        for obj in objects where obj.kind == .table {
            if result.count >= 40 { break }
            if let structure = try? await describeTable(database: database, table: obj.name) {
                result[obj.name] = structure.columns
            }
        }
        return result
    }

    func beginTransaction() async throws {
        switch profile.kind {
        case .mysql:
            _ = try await execute(sql: "START TRANSACTION;")
        case .sqlite, .postgresql, .duckdb, .clickhouse:
            _ = try await execute(sql: "BEGIN;")
        case .redis, .mongodb:
            if profile.kind == .redis {
                _ = try await execute(sql: "MULTI")
            }
        }
    }

    func commitTransaction() async throws {
        switch profile.kind {
        case .redis:
            _ = try await execute(sql: "EXEC")
        case .mongodb:
            break
        default:
            _ = try await execute(sql: "COMMIT;")
        }
    }

    func rollbackTransaction() async throws {
        switch profile.kind {
        case .redis:
            _ = try await execute(sql: "DISCARD")
        case .mongodb:
            break
        default:
            _ = try await execute(sql: "ROLLBACK;")
        }
    }

    func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String {
        if object.kind == .table || object.kind == .view {
            let structure = try await describeTable(database: database, table: object.name)
            return structure.ddl ?? ""
        }
        return "-- \(object.kind.rawValue.uppercased()) \(object.name)"
    }

    func setTriggerEnabled(database: String?, triggerName: String, tableName: String?, enabled: Bool) async throws {
        throw DatabaseError.unsupportedFeature("Trigger toggle is not supported on this engine.")
    }

    func fetchLockWaits() async throws -> [LockWaitItem] {
        []
    }

    func fetchServerMetrics() async throws -> ServerMetricsSample? {
        nil
    }
}

public protocol DatabaseDriver: Sendable {
    var kind: DatabaseKind { get }
    var capabilities: DriverCapabilities { get }
    var dialect: any SQLDialect { get }

    func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection
    func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection
}

public extension DatabaseDriver {
    func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password)
    }
}
