import Foundation

public enum DatabaseKind: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case sqlite
    case postgresql
    case mysql

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sqlite: return "SQLite"
        case .postgresql: return "PostgreSQL"
        case .mysql: return "MySQL"
        }
    }

    public var defaultPort: Int? {
        switch self {
        case .sqlite: return nil
        case .postgresql: return 5432
        case .mysql: return 3306
        }
    }

    public var isFileBased: Bool {
        self == .sqlite
    }
}

public enum ConnectionEnvironment: String, Codable, CaseIterable, Sendable, Hashable {
    case development
    case staging
    case production

    public var displayName: String {
        switch self {
        case .development: return "Development"
        case .staging: return "Staging"
        case .production: return "Production"
        }
    }

    public var shortTag: String {
        switch self {
        case .development: return "DEV"
        case .staging: return "STG"
        case .production: return "PROD"
        }
    }
}

public struct SSHTunnelConfig: Codable, Sendable, Hashable {
    public var isEnabled: Bool
    public var host: String
    public var port: Int
    public var username: String
    public var privateKeyPath: String?

    public init(
        isEnabled: Bool = false,
        host: String = "",
        port: Int = 22,
        username: String = "",
        privateKeyPath: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.host = host
        self.port = port
        self.username = username
        self.privateKeyPath = privateKeyPath
    }
}

public struct ConnectionProfile: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var kind: DatabaseKind
    public var environment: ConnectionEnvironment
    public var isReadOnly: Bool
    public var filePath: String?
    public var host: String?
    public var port: Int?
    public var databaseName: String?
    public var selectedDatabases: [String]
    public var username: String?
    public var useSSL: Bool
    public var sshTunnel: SSHTunnelConfig?
    public var groupName: String?
    public var tags: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        kind: DatabaseKind,
        environment: ConnectionEnvironment = .development,
        isReadOnly: Bool = false,
        filePath: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        databaseName: String? = nil,
        selectedDatabases: [String] = [],
        username: String? = nil,
        useSSL: Bool = false,
        sshTunnel: SSHTunnelConfig? = nil,
        groupName: String? = nil,
        tags: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.environment = environment
        self.isReadOnly = isReadOnly
        self.filePath = filePath
        self.host = host
        self.port = port ?? kind.defaultPort
        let normalizedSelected = Array(NSOrderedSet(array: selectedDatabases.filter { !$0.isEmpty })) as? [String] ?? []
        self.selectedDatabases = normalizedSelected
        self.databaseName = databaseName ?? normalizedSelected.first
        self.username = username
        self.useSSL = useSSL
        self.sshTunnel = sshTunnel
        self.groupName = Self.normalizeGroupName(groupName)
        self.tags = Self.normalizeTags(tags)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, environment, isReadOnly, filePath, host, port
        case databaseName, selectedDatabases, username, useSSL, sshTunnel, groupName, tags, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(DatabaseKind.self, forKey: .kind)
        environment = try c.decodeIfPresent(ConnectionEnvironment.self, forKey: .environment) ?? .development
        isReadOnly = try c.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        filePath = try c.decodeIfPresent(String.self, forKey: .filePath)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        databaseName = try c.decodeIfPresent(String.self, forKey: .databaseName)
        let decodedSelected = try c.decodeIfPresent([String].self, forKey: .selectedDatabases) ?? []
        if decodedSelected.isEmpty, let db = databaseName, !db.isEmpty {
            selectedDatabases = [db]
        } else {
            selectedDatabases = decodedSelected
        }
        username = try c.decodeIfPresent(String.self, forKey: .username)
        useSSL = try c.decodeIfPresent(Bool.self, forKey: .useSSL) ?? false
        sshTunnel = try c.decodeIfPresent(SSHTunnelConfig.self, forKey: .sshTunnel)
        groupName = Self.normalizeGroupName(try c.decodeIfPresent(String.self, forKey: .groupName))
        tags = Self.normalizeTags(try c.decodeIfPresent([String].self, forKey: .tags) ?? [])
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public static func normalizeGroupName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func normalizeTags(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in rawTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    public var effectiveDatabases: [String] {
        if !selectedDatabases.isEmpty {
            return selectedDatabases
        }
        if let databaseName, !databaseName.isEmpty {
            return [databaseName]
        }
        return []
    }

    public var subtitle: String {
        if kind.isFileBased {
            return filePath ?? ":memory:"
        }
        let targetHost = host ?? "localhost"
        let targetPort = port ?? kind.defaultPort ?? 0
        let dbs = effectiveDatabases
        if dbs.count > 1 {
            return "\(targetHost):\(targetPort) (\(dbs.count) DBs)"
        }
        let db = dbs.first.map { "/\($0)" } ?? ""
        return "\(targetHost):\(targetPort)\(db)"
    }
}

public struct ParsedConnectionURI: Sendable, Equatable {
    public var kind: DatabaseKind
    public var host: String?
    public var port: Int?
    public var database: String?
    public var username: String?
    public var password: String?
    public var filePath: String?
    public var useSSL: Bool

    public static func parse(_ raw: String) -> ParsedConnectionURI? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") || trimmed.hasSuffix(".sqlite") || trimmed.hasSuffix(".sqlite3") || trimmed.hasSuffix(".db") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return ParsedConnectionURI(kind: .sqlite, host: nil, port: nil, database: nil, username: nil, password: nil, filePath: expanded, useSSL: false)
        }

        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased() else {
            return nil
        }

        if scheme == "sqlite" || scheme == "file" {
            let path = comps.path.isEmpty ? nil : comps.path
            return ParsedConnectionURI(kind: .sqlite, host: nil, port: nil, database: nil, username: nil, password: nil, filePath: path, useSSL: false)
        }

        let dbKind: DatabaseKind
        switch scheme {
        case "mysql", "mysql2": dbKind = .mysql
        case "postgres", "postgresql": dbKind = .postgresql
        default: return nil
        }

        let dbName = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let sslParam = comps.queryItems?.first(where: { $0.name.lowercased() == "sslmode" || $0.name.lowercased() == "ssl" })?.value?.lowercased()
        let useSSL = sslParam == "require" || sslParam == "verify-full" || sslParam == "true" || sslParam == "1"

        return ParsedConnectionURI(
            kind: dbKind,
            host: comps.host ?? "localhost",
            port: comps.port ?? dbKind.defaultPort,
            database: dbName.isEmpty ? nil : dbName,
            username: comps.user?.removingPercentEncoding,
            password: comps.password?.removingPercentEncoding,
            filePath: nil,
            useSSL: useSSL
        )
    }
}

public enum CellValue: Sendable, Hashable, Codable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case boolean(Bool)
    case blob(Data)

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var int64Value: Int64? {
        switch self {
        case .integer(let value): return value
        case .real(let value): return Int64(value)
        case .text(let value): return Int64(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    public var nonEmptyString: String? {
        guard !isNull else { return nil }
        let trimmed = displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var displayText: String {
        switch self {
        case .null:
            return "NULL"
        case .integer(let value):
            return String(value)
        case .real(let value):
            return String(value)
        case .text(let value):
            return value
        case .boolean(let value):
            return value ? "true" : "false"
        case .blob(let data):
            return "<BLOB \(data.count) bytes>"
        }
    }

    public var editableString: String {
        switch self {
        case .null:
            return ""
        case .integer(let value):
            return String(value)
        case .real(let value):
            return String(value)
        case .text(let value):
            return value
        case .boolean(let value):
            return value ? "true" : "false"
        case .blob(let data):
            return data.base64EncodedString()
        }
    }

    /// Parses user input from an inline editor back into a typed CellValue, preserving column affinity when appropriate.
    public static func fromUserInput(_ input: String, hintType: String?) -> CellValue {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.uppercased() == "NULL" {
            return .null
        }
        let normalizedHint = (hintType ?? "").uppercased()
        if normalizedHint.contains("INT"), let intVal = Int64(trimmed) {
            return .integer(intVal)
        }
        if (normalizedHint.contains("REAL") || normalizedHint.contains("FLOAT") || normalizedHint.contains("DOUBLE") || normalizedHint.contains("NUMERIC") || normalizedHint.contains("DECIMAL")),
           let doubleVal = Double(trimmed) {
            return .real(doubleVal)
        }
        if normalizedHint.contains("BOOL") {
            let lower = trimmed.lowercased()
            if lower == "true" || lower == "1" { return .boolean(true) }
            if lower == "false" || lower == "0" { return .boolean(false) }
        }
        return .text(input)
    }
}

public struct ColumnMetadata: Sendable, Hashable, Codable, Identifiable {
    public var id: String { name }
    public var name: String
    public var declaredType: String
    public var isNullable: Bool
    public var isPrimaryKey: Bool
    public var defaultValue: String?

    public init(
        name: String,
        declaredType: String = "",
        isNullable: Bool = true,
        isPrimaryKey: Bool = false,
        defaultValue: String? = nil
    ) {
        self.name = name
        self.declaredType = declaredType
        self.isNullable = isNullable
        self.isPrimaryKey = isPrimaryKey
        self.defaultValue = defaultValue
    }
}

public struct IndexMetadata: Sendable, Hashable, Codable, Identifiable {
    public var id: String { name }
    public var name: String
    public var isUnique: Bool
    public var columns: [String]
    public var ddl: String?

    public init(name: String, isUnique: Bool, columns: [String], ddl: String? = nil) {
        self.name = name
        self.isUnique = isUnique
        self.columns = columns
        self.ddl = ddl
    }
}

public struct ForeignKeyMetadata: Sendable, Hashable, Codable, Identifiable {
    public var id: String { "\(fromColumn)->\(toTable).\(toColumn)" }
    public var fromColumn: String
    public var toTable: String
    public var toColumn: String
    public var onUpdate: String
    public var onDelete: String

    public init(fromColumn: String, toTable: String, toColumn: String, onUpdate: String, onDelete: String) {
        self.fromColumn = fromColumn
        self.toTable = toTable
        self.toColumn = toColumn
        self.onUpdate = onUpdate
        self.onDelete = onDelete
    }
}

public enum TableObjectKind: String, Sendable, Hashable, Codable {
    case table
    case view
    case index
}

public struct DatabaseObjectSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: String { "\(schema ?? "main").\(kind.rawValue).\(name)" }
    public var schema: String?
    public var name: String
    public var kind: TableObjectKind
    public var rowCountEstimate: Int64?

    public init(schema: String? = nil, name: String, kind: TableObjectKind, rowCountEstimate: Int64? = nil) {
        self.schema = schema
        self.name = name
        self.kind = kind
        self.rowCountEstimate = rowCountEstimate
    }
}

public struct TableMetadataSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: String { "\(database ?? schema ?? "main").\(kind.rawValue).\(name)" }
    public var database: String?
    public var schema: String?
    public var name: String
    public var kind: TableObjectKind
    public var engine: String?
    public var rowCountEstimate: Int64?
    public var dataBytes: Int64?
    public var indexBytes: Int64?
    public var totalBytes: Int64?
    public var autoIncrement: Int64?
    public var collation: String?
    public var createdAt: String?
    public var updatedAt: String?
    public var comment: String?
    public var columnCount: Int?

    public init(
        database: String? = nil,
        schema: String? = nil,
        name: String,
        kind: TableObjectKind = .table,
        engine: String? = nil,
        rowCountEstimate: Int64? = nil,
        dataBytes: Int64? = nil,
        indexBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        autoIncrement: Int64? = nil,
        collation: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        comment: String? = nil,
        columnCount: Int? = nil
    ) {
        self.database = database
        self.schema = schema
        self.name = name
        self.kind = kind
        self.engine = engine
        self.rowCountEstimate = rowCountEstimate
        self.dataBytes = dataBytes
        self.indexBytes = indexBytes
        self.totalBytes = totalBytes ?? {
            if let dataBytes, let indexBytes { return dataBytes + indexBytes }
            return dataBytes ?? indexBytes
        }()
        self.autoIncrement = autoIncrement
        self.collation = collation
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.comment = comment
        self.columnCount = columnCount
    }
}

public struct TableStructure: Sendable, Hashable, Codable {
    public var schema: String?
    public var name: String
    public var columns: [ColumnMetadata]
    public var indexes: [IndexMetadata]
    public var foreignKeys: [ForeignKeyMetadata]
    public var ddl: String?

    public init(
        schema: String? = nil,
        name: String,
        columns: [ColumnMetadata],
        indexes: [IndexMetadata] = [],
        foreignKeys: [ForeignKeyMetadata] = [],
        ddl: String? = nil
    ) {
        self.schema = schema
        self.name = name
        self.columns = columns
        self.indexes = indexes
        self.foreignKeys = foreignKeys
        self.ddl = ddl
    }
}

public struct TableSortOrder: Sendable, Hashable, Codable {
    public var column: String
    public var ascending: Bool

    public init(column: String, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

public enum FilterOperator: String, CaseIterable, Sendable, Hashable, Codable {
    case equals = "="
    case notEquals = "!="
    case contains = "CONTAINS"
    case greaterThan = ">"
    case lessThan = "<"
    case isNull = "IS NULL"
    case isNotNull = "IS NOT NULL"

    public var requiresValue: Bool {
        self != .isNull && self != .isNotNull
    }
}

public struct TableFilter: Sendable, Hashable, Codable {
    public var column: String
    public var op: FilterOperator
    public var value: String

    public init(column: String, op: FilterOperator, value: String = "") {
        self.column = column
        self.op = op
        self.value = value
    }
}

public struct PageRequest: Sendable, Hashable, Codable {
    public var offset: Int
    public var limit: Int

    public init(offset: Int = 0, limit: Int = 500) {
        self.offset = max(0, offset)
        self.limit = max(1, min(limit, 10_000))
    }
}

public struct QueryResult: Sendable, Hashable {
    public let id: UUID
    public var columns: [ColumnMetadata]
    public var rows: [[CellValue]]
    public var totalRowCount: Int64?
    public var affectedRows: Int
    public var executionTimeMs: Double
    public var executedSQL: String
    public var sourceTable: String?
    public var primaryKeyColumns: [String]

    public var isEditable: Bool {
        sourceTable != nil && !primaryKeyColumns.isEmpty
    }

    public init(
        id: UUID = UUID(),
        columns: [ColumnMetadata],
        rows: [[CellValue]],
        totalRowCount: Int64? = nil,
        affectedRows: Int = 0,
        executionTimeMs: Double = 0,
        executedSQL: String = "",
        sourceTable: String? = nil,
        primaryKeyColumns: [String] = []
    ) {
        self.id = id
        self.columns = columns
        self.rows = rows
        self.totalRowCount = totalRowCount
        self.affectedRows = affectedRows
        self.executionTimeMs = executionTimeMs
        self.executedSQL = executedSQL
        self.sourceTable = sourceTable
        self.primaryKeyColumns = primaryKeyColumns
    }
}

public struct QueryHistoryItem: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var connectionID: UUID
    public var sql: String
    public var executedAt: Date
    public var durationMs: Double
    public var succeeded: Bool
    public var errorMessage: String?
    public var rowCount: Int?

    public init(
        id: UUID = UUID(),
        connectionID: UUID,
        sql: String,
        executedAt: Date = Date(),
        durationMs: Double,
        succeeded: Bool,
        errorMessage: String? = nil,
        rowCount: Int? = nil
    ) {
        self.id = id
        self.connectionID = connectionID
        self.sql = sql
        self.executedAt = executedAt
        self.durationMs = durationMs
        self.succeeded = succeeded
        self.errorMessage = errorMessage
        self.rowCount = rowCount
    }
}
