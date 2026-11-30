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
    func qualifiedTableName(table: String, schema: String?) -> String {
        if let schema, !schema.isEmpty {
            return "\(quoteIdentifier(schema)).\(quoteIdentifier(table))"
        }
        return quoteIdentifier(table)
    }

    func buildWhereClause(_ filter: TableFilter?) -> String {
        guard let filter else { return "" }
        let col = quoteIdentifier(filter.column)
        switch filter.op {
        case .equals:
            return "WHERE \(col) = \(formatLiteral(.text(filter.value)))"
        case .notEquals:
            return "WHERE \(col) != \(formatLiteral(.text(filter.value)))"
        case .contains:
            let escaped = filter.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return "WHERE CAST(\(col) AS TEXT) LIKE \(formatLiteral(.text("%\(escaped)%"))) ESCAPE '\\'"
        case .greaterThan:
            if let num = Int64(filter.value) {
                return "WHERE \(col) > \(num)"
            }
            if let real = Double(filter.value) {
                return "WHERE \(col) > \(real)"
            }
            return "WHERE \(col) > \(formatLiteral(.text(filter.value)))"
        case .lessThan:
            if let num = Int64(filter.value) {
                return "WHERE \(col) < \(num)"
            }
            if let real = Double(filter.value) {
                return "WHERE \(col) < \(real)"
            }
            return "WHERE \(col) < \(formatLiteral(.text(filter.value)))"
        case .isNull:
            return "WHERE \(col) IS NULL"
        case .isNotNull:
            return "WHERE \(col) IS NOT NULL"
        }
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
    func execute(sql: String) async throws -> QueryResult
    func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int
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
}

public protocol DatabaseDriver: Sendable {
    var kind: DatabaseKind { get }
    var capabilities: DriverCapabilities { get }
    var dialect: any SQLDialect { get }

    func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection
}
