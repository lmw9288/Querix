import Foundation

public enum DatabaseKind: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case sqlite
    case postgresql
    case mysql
    case redis
    case duckdb
    case clickhouse
    case mongodb

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sqlite: return "SQLite"
        case .postgresql: return "PostgreSQL"
        case .mysql: return "MySQL"
        case .redis: return "Redis"
        case .duckdb: return "DuckDB"
        case .clickhouse: return "ClickHouse"
        case .mongodb: return "MongoDB"
        }
    }

    public var defaultPort: Int? {
        switch self {
        case .sqlite, .duckdb: return nil
        case .postgresql: return 5432
        case .mysql: return 3306
        case .redis: return 6379
        case .clickhouse: return 8123
        case .mongodb: return 27017
        }
    }

    public var isFileBased: Bool {
        self == .sqlite || self == .duckdb
    }

    public var isKeyValue: Bool {
        self == .redis
    }

    public var isDocumentStore: Bool {
        self == .mongodb
    }
}

public enum SSLMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case disable
    case prefer
    case require
    case verifyCA = "verify-ca"
    case verifyFull = "verify-full"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disable: return "Disable"
        case .prefer: return "Prefer"
        case .require: return "Require"
        case .verifyCA: return "Verify CA"
        case .verifyFull: return "Verify Full"
        }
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
    public var usesPassphraseOrPassword: Bool
    public var proxyJump: String?
    public var serverAliveInterval: Int

    public init(
        isEnabled: Bool = false,
        host: String = "",
        port: Int = 22,
        username: String = "",
        privateKeyPath: String? = nil,
        usesPassphraseOrPassword: Bool = false,
        proxyJump: String? = nil,
        serverAliveInterval: Int = 30
    ) {
        self.isEnabled = isEnabled
        self.host = host
        self.port = port
        self.username = username
        self.privateKeyPath = privateKeyPath
        self.usesPassphraseOrPassword = usesPassphraseOrPassword
        self.proxyJump = proxyJump
        self.serverAliveInterval = serverAliveInterval
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled, host, port, username, privateKeyPath, usesPassphraseOrPassword, proxyJump, serverAliveInterval
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        privateKeyPath = try c.decodeIfPresent(String.self, forKey: .privateKeyPath)
        usesPassphraseOrPassword = try c.decodeIfPresent(Bool.self, forKey: .usesPassphraseOrPassword) ?? false
        proxyJump = try c.decodeIfPresent(String.self, forKey: .proxyJump)
        serverAliveInterval = try c.decodeIfPresent(Int.self, forKey: .serverAliveInterval) ?? 30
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
    public var sslMode: SSLMode?
    public var sslRootCertPath: String?
    public var sslClientCertPath: String?
    public var sslClientKeyPath: String?
    public var sshTunnel: SSHTunnelConfig?
    public var queryTimeoutSeconds: Int?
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
        sslMode: SSLMode? = nil,
        sslRootCertPath: String? = nil,
        sslClientCertPath: String? = nil,
        sslClientKeyPath: String? = nil,
        sshTunnel: SSHTunnelConfig? = nil,
        queryTimeoutSeconds: Int? = nil,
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
        let resolvedSSLMode = sslMode ?? (useSSL ? .require : .disable)
        self.sslMode = resolvedSSLMode
        self.useSSL = resolvedSSLMode != .disable
        self.sslRootCertPath = Self.normalizeGroupName(sslRootCertPath)
        self.sslClientCertPath = Self.normalizeGroupName(sslClientCertPath)
        self.sslClientKeyPath = Self.normalizeGroupName(sslClientKeyPath)
        self.sshTunnel = sshTunnel
        self.queryTimeoutSeconds = queryTimeoutSeconds
        self.groupName = Self.normalizeGroupName(groupName)
        self.tags = Self.normalizeTags(tags)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var effectiveSSLMode: SSLMode {
        if let sslMode {
            return sslMode
        }
        return useSSL ? .require : .disable
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, environment, isReadOnly, filePath, host, port
        case databaseName, selectedDatabases, username, useSSL, sslMode, sslRootCertPath, sslClientCertPath, sslClientKeyPath, sshTunnel, queryTimeoutSeconds, groupName, tags, createdAt, updatedAt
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
        let decodedUseSSL = try c.decodeIfPresent(Bool.self, forKey: .useSSL) ?? false
        let decodedSSLMode = try c.decodeIfPresent(SSLMode.self, forKey: .sslMode)
        sslMode = decodedSSLMode ?? (decodedUseSSL ? .require : .disable)
        useSSL = (sslMode != .disable) || decodedUseSSL
        sslRootCertPath = Self.normalizeGroupName(try c.decodeIfPresent(String.self, forKey: .sslRootCertPath))
        sslClientCertPath = Self.normalizeGroupName(try c.decodeIfPresent(String.self, forKey: .sslClientCertPath))
        sslClientKeyPath = Self.normalizeGroupName(try c.decodeIfPresent(String.self, forKey: .sslClientKeyPath))
        sshTunnel = try c.decodeIfPresent(SSHTunnelConfig.self, forKey: .sshTunnel)
        queryTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .queryTimeoutSeconds)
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

        if trimmed.hasSuffix(".duckdb") || trimmed.hasSuffix(".ddb") || trimmed.hasSuffix(".parquet") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return ParsedConnectionURI(kind: .duckdb, host: nil, port: nil, database: nil, username: nil, password: nil, filePath: expanded, useSSL: false)
        }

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

        if scheme == "duckdb" {
            let path = comps.path.isEmpty ? nil : comps.path
            return ParsedConnectionURI(kind: .duckdb, host: nil, port: nil, database: nil, username: nil, password: nil, filePath: path, useSSL: false)
        }

        let dbKind: DatabaseKind
        let defaultSSLFromScheme: Bool
        switch scheme {
        case "mysql", "mysql2":
            dbKind = .mysql
            defaultSSLFromScheme = false
        case "postgres", "postgresql":
            dbKind = .postgresql
            defaultSSLFromScheme = false
        case "redis":
            dbKind = .redis
            defaultSSLFromScheme = false
        case "rediss":
            dbKind = .redis
            defaultSSLFromScheme = true
        case "clickhouse", "ch":
            dbKind = .clickhouse
            defaultSSLFromScheme = false
        case "clickhouses", "https":
            dbKind = .clickhouse
            defaultSSLFromScheme = true
        case "mongodb", "mongo":
            dbKind = .mongodb
            defaultSSLFromScheme = false
        case "mongodb+srv":
            dbKind = .mongodb
            defaultSSLFromScheme = true
        default:
            return nil
        }

        let dbName = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let sslParam = comps.queryItems?.first(where: { $0.name.lowercased() == "sslmode" || $0.name.lowercased() == "ssl" })?.value?.lowercased()
        let useSSL = defaultSSLFromScheme || sslParam == "require" || sslParam == "verify-ca" || sslParam == "verify-full" || sslParam == "true" || sslParam == "1"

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

public enum TableObjectKind: String, Sendable, Hashable, Codable, CaseIterable {
    case table
    case view
    case index
    case trigger
    case function
    case procedure
    case sequence
    case enumType
    case key
}

public struct DatabaseObjectSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: String { "\(schema ?? "main").\(kind.rawValue).\(name)" }
    public var schema: String?
    public var name: String
    public var kind: TableObjectKind
    public var rowCountEstimate: Int64?
    public var detail: String?

    public init(
        schema: String? = nil,
        name: String,
        kind: TableObjectKind,
        rowCountEstimate: Int64? = nil,
        detail: String? = nil
    ) {
        self.schema = schema
        self.name = name
        self.kind = kind
        self.rowCountEstimate = rowCountEstimate
        self.detail = detail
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
    case startsWith = "STARTS WITH"
    case greaterThan = ">"
    case greaterOrEqual = ">="
    case lessThan = "<"
    case lessOrEqual = "<="
    case isNull = "IS NULL"
    case isNotNull = "IS NOT NULL"

    public var requiresValue: Bool {
        self != .isNull && self != .isNotNull
    }
}

public enum FilterCombinator: String, CaseIterable, Sendable, Hashable, Codable {
    case and = "AND"
    case or = "OR"
}

public struct TableFilterCondition: Identifiable, Sendable, Hashable, Codable {
    public var id: UUID
    public var column: String
    public var op: FilterOperator
    public var value: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        column: String,
        op: FilterOperator,
        value: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.column = column
        self.op = op
        self.value = value
        self.isEnabled = isEnabled
    }
}

public struct TableFilterSpec: Sendable, Hashable, Codable {
    public var conditions: [TableFilterCondition]
    public var combinator: FilterCombinator
    public var rawWhere: String

    public init(
        conditions: [TableFilterCondition] = [],
        combinator: FilterCombinator = .and,
        rawWhere: String = ""
    ) {
        self.conditions = conditions
        self.combinator = combinator
        self.rawWhere = rawWhere
    }

    public init(legacyFilter: TableFilter?) {
        if let legacyFilter {
            self.conditions = [TableFilterCondition(column: legacyFilter.column, op: legacyFilter.op, value: legacyFilter.value)]
        } else {
            self.conditions = []
        }
        self.combinator = .and
        self.rawWhere = ""
    }

    public var activeConditions: [TableFilterCondition] {
        conditions.filter { cond in
            cond.isEnabled && !cond.column.isEmpty && (!cond.op.requiresValue || !cond.value.isEmpty)
        }
    }

    public var trimmedRawWhere: String? {
        let trimmed = rawWhere.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.uppercased().hasPrefix("WHERE ") {
            return String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    public var isEmpty: Bool {
        activeConditions.isEmpty && trimmedRawWhere == nil
    }
}

public struct TableGridColumnStats: Sendable, Hashable {
    public var columnName: String
    public var rowCount: Int
    public var nonNullCount: Int
    public var nullCount: Int
    public var numericCount: Int
    public var sum: Double?
    public var average: Double?
    public var minValue: Double?
    public var maxValue: Double?

    public static func compute(
        result: QueryResult,
        columnName: String,
        rowIndices: [Int]? = nil,
        pendingChanges: PendingChangeSet? = nil
    ) -> TableGridColumnStats? {
        guard let colIdx = result.columns.firstIndex(where: { $0.name == columnName }) else { return nil }
        let targetRows = rowIndices ?? Array(result.rows.indices)
        var nonNull = 0
        var nulls = 0
        var numbers: [Double] = []

        for r in targetRows where r >= 0 && r < result.rows.count && colIdx < result.rows[r].count {
            let val = pendingChanges?.effectiveValue(rowIndex: r, column: columnName, original: result.rows[r][colIdx])
                ?? result.rows[r][colIdx]
            if val.isNull {
                nulls += 1
            } else {
                nonNull += 1
                switch val {
                case .integer(let v): numbers.append(Double(v))
                case .real(let v) where v.isFinite: numbers.append(v)
                case .text(let s):
                    if let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
                        numbers.append(d)
                    }
                default:
                    break
                }
            }
        }

        let sumVal: Double? = numbers.isEmpty ? nil : numbers.reduce(0, +)
        let avgVal: Double? = sumVal.map { $0 / Double(numbers.count) }
        return TableGridColumnStats(
            columnName: columnName,
            rowCount: nonNull + nulls,
            nonNullCount: nonNull,
            nullCount: nulls,
            numericCount: numbers.count,
            sum: sumVal,
            average: avgVal,
            minValue: numbers.min(),
            maxValue: numbers.max()
        )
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

public struct QueryResult: Sendable, Hashable, Codable {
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

public struct SavedQuery: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var sql: String
    public var folder: String?
    public var database: String?
    public var connectionID: UUID?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        sql: String,
        folder: String? = nil,
        database: String? = nil,
        connectionID: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.sql = sql
        self.folder = folder
        self.database = database
        self.connectionID = connectionID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct WorkspaceTabSnapshot: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case tableData
        case tableStructure
        case tableMetadataList
        case erDiagram
        case sqlConsole
        case notebook
        case dashboard
        case redisBrowser
    }

    public var kind: Kind
    public var database: String?
    public var tableName: String?
    public var title: String?
    public var sqlText: String?

    public init(
        kind: Kind,
        database: String? = nil,
        tableName: String? = nil,
        title: String? = nil,
        sqlText: String? = nil
    ) {
        self.kind = kind
        self.database = database
        self.tableName = tableName
        self.title = title
        self.sqlText = sqlText
    }
}

public struct WorkspaceSessionSnapshot: Codable, Sendable, Hashable {
    public var connectionID: UUID
    public var tabs: [WorkspaceTabSnapshot]
    public var selectedTabIndex: Int
    public var updatedAt: Date

    public init(
        connectionID: UUID,
        tabs: [WorkspaceTabSnapshot],
        selectedTabIndex: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.connectionID = connectionID
        self.tabs = tabs
        self.selectedTabIndex = selectedTabIndex
        self.updatedAt = updatedAt
    }
}

public struct ServerActivityItem: Identifiable, Sendable, Hashable {
    public var id: String { pid }
    public var pid: String
    public var user: String
    public var database: String
    public var state: String
    public var durationText: String
    public var query: String
    public var isWaiting: Bool

    public init(
        pid: String,
        user: String,
        database: String,
        state: String,
        durationText: String,
        query: String,
        isWaiting: Bool = false
    ) {
        self.pid = pid
        self.user = user
        self.database = database
        self.state = state
        self.durationText = durationText
        self.query = query
        self.isWaiting = isWaiting
    }
}

public struct SQLiteMaintenanceInfo: Sendable, Hashable {
    public var pageSize: Int64
    public var pageCount: Int64
    public var freelistCount: Int64
    public var journalMode: String
    public var integrityCheck: String?

    public var estimatedFileBytes: Int64 { pageSize * pageCount }
    public var reclaimableBytes: Int64 { pageSize * freelistCount }

    public init(
        pageSize: Int64 = 0,
        pageCount: Int64 = 0,
        freelistCount: Int64 = 0,
        journalMode: String = "delete",
        integrityCheck: String? = nil
    ) {
        self.pageSize = pageSize
        self.pageCount = pageCount
        self.freelistCount = freelistCount
        self.journalMode = journalMode
        self.integrityCheck = integrityCheck
    }
}

public enum MaskingStrategy: String, Codable, CaseIterable, Sendable, Hashable {
    case partial
    case redact
    case hash
}

public struct DataMaskingRule: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var columnPattern: String
    public var strategy: MaskingStrategy
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        columnPattern: String,
        strategy: MaskingStrategy = .partial,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.columnPattern = columnPattern
        self.strategy = strategy
        self.isEnabled = isEnabled
    }
}

public struct WriteAuditEntry: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var timestamp: Date
    public var connectionID: UUID
    public var connectionName: String
    public var environment: ConnectionEnvironment
    public var database: String?
    public var sql: String
    public var affectedRows: Int?
    public var succeeded: Bool
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        connectionID: UUID,
        connectionName: String,
        environment: ConnectionEnvironment,
        database: String? = nil,
        sql: String,
        affectedRows: Int? = nil,
        succeeded: Bool,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.connectionID = connectionID
        self.connectionName = connectionName
        self.environment = environment
        self.database = database
        self.sql = sql
        self.affectedRows = affectedRows
        self.succeeded = succeeded
        self.errorMessage = errorMessage
    }
}

public struct RowUndoSnapshot: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var timestamp: Date
    public var connectionID: UUID
    public var connectionName: String
    public var database: String?
    public var tableName: String
    public var originalSQL: String
    public var operationVerb: String
    public var columns: [ColumnMetadata]
    public var rows: [[CellValue]]
    public var primaryKeys: [String]
    public var restoreSQL: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        connectionID: UUID,
        connectionName: String,
        database: String? = nil,
        tableName: String,
        originalSQL: String,
        operationVerb: String,
        columns: [ColumnMetadata],
        rows: [[CellValue]],
        primaryKeys: [String],
        restoreSQL: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.connectionID = connectionID
        self.connectionName = connectionName
        self.database = database
        self.tableName = tableName
        self.originalSQL = originalSQL
        self.operationVerb = operationVerb
        self.columns = columns
        self.rows = rows
        self.primaryKeys = primaryKeys
        self.restoreSQL = restoreSQL
    }
}

public struct ChangeTicket: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var createdAt: Date
    public var title: String
    public var sourceEnv: String
    public var targetEnv: String
    public var forwardSQL: String
    public var rollbackSQL: String
    public var notes: String

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        title: String,
        sourceEnv: String,
        targetEnv: String,
        forwardSQL: String,
        rollbackSQL: String,
        notes: String = ""
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.sourceEnv = sourceEnv
        self.targetEnv = targetEnv
        self.forwardSQL = forwardSQL
        self.rollbackSQL = rollbackSQL
        self.notes = notes
    }
}

public struct SQLLocalHistoryEntry: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var consoleID: UUID
    public var connectionID: UUID?
    public var timestamp: Date
    public var sqlText: String
    public var label: String

    public init(
        id: UUID = UUID(),
        consoleID: UUID,
        connectionID: UUID?,
        timestamp: Date = Date(),
        sqlText: String,
        label: String = "Auto"
    ) {
        self.id = id
        self.consoleID = consoleID
        self.connectionID = connectionID
        self.timestamp = timestamp
        self.sqlText = sqlText
        self.label = label
    }
}

public enum SchemaLintSeverity: String, Codable, Sendable, Hashable {
    case critical
    case warning
    case info
}

public struct SchemaLintFinding: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let severity: SchemaLintSeverity
    public let tableName: String
    public let ruleCode: String
    public let title: String
    public let detail: String
    public let suggestedFixSQL: String?

    public init(
        id: UUID = UUID(),
        severity: SchemaLintSeverity,
        tableName: String,
        ruleCode: String,
        title: String,
        detail: String,
        suggestedFixSQL: String? = nil
    ) {
        self.id = id
        self.severity = severity
        self.tableName = tableName
        self.ruleCode = ruleCode
        self.title = title
        self.detail = detail
        self.suggestedFixSQL = suggestedFixSQL
    }
}

public struct LockWaitItem: Identifiable, Sendable, Hashable {
    public var id: String { "\(blockingPID)->\(waitingPID)" }
    public let blockingPID: String
    public let blockingUser: String
    public let blockingQuery: String
    public let waitingPID: String
    public let waitingUser: String
    public let waitingQuery: String
    public let lockDetail: String

    public init(
        blockingPID: String,
        blockingUser: String,
        blockingQuery: String,
        waitingPID: String,
        waitingUser: String,
        waitingQuery: String,
        lockDetail: String = ""
    ) {
        self.blockingPID = blockingPID
        self.blockingUser = blockingUser
        self.blockingQuery = blockingQuery
        self.waitingPID = waitingPID
        self.waitingUser = waitingUser
        self.waitingQuery = waitingQuery
        self.lockDetail = lockDetail
    }
}

public struct ServerMetricsSample: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let activeSessions: Int
    public let waitingSessions: Int
    public let totalSessions: Int
    public let cacheHitRatio: Double?
    public let throughputQPS: Double?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        activeSessions: Int,
        waitingSessions: Int,
        totalSessions: Int,
        cacheHitRatio: Double? = nil,
        throughputQPS: Double? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.activeSessions = activeSessions
        self.waitingSessions = waitingSessions
        self.totalSessions = totalSessions
        self.cacheHitRatio = cacheHitRatio
        self.throughputQPS = throughputQPS
    }
}

// MARK: - Semantic Glossary, SQL Notebook & Dashboard Models

public struct SemanticGlossaryEntry: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var connectionID: UUID?
    public var term: String
    public var definition: String
    public var sqlHint: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        connectionID: UUID? = nil,
        term: String,
        definition: String,
        sqlHint: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.connectionID = connectionID
        self.term = term
        self.definition = definition
        self.sqlHint = sqlHint
        self.updatedAt = updatedAt
    }
}

public enum SQLNotebookCellKind: String, Codable, Sendable, Hashable, CaseIterable {
    case markdown
    case sql
}

public struct SQLNotebookCell: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var kind: SQLNotebookCellKind
    public var title: String
    public var content: String
    public var lastExecutionMs: Double?
    public var lastRowCount: Int?
    public var lastError: String?

    public init(
        id: UUID = UUID(),
        kind: SQLNotebookCellKind,
        title: String = "",
        content: String = "",
        lastExecutionMs: Double? = nil,
        lastRowCount: Int? = nil,
        lastError: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.content = content
        self.lastExecutionMs = lastExecutionMs
        self.lastRowCount = lastRowCount
        self.lastError = lastError
    }
}

public struct SQLNotebookDocument: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var connectionID: UUID?
    public var title: String
    public var database: String?
    public var cells: [SQLNotebookCell]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        connectionID: UUID? = nil,
        title: String = "Untitled Runbook",
        database: String? = nil,
        cells: [SQLNotebookCell] = [
            SQLNotebookCell(kind: .markdown, title: "Overview", content: "## Runbook Notes\nDocument investigation context, hypotheses, and verification steps."),
            SQLNotebookCell(kind: .sql, title: "Step 1", content: "SELECT 1 AS health_check;")
        ],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.connectionID = connectionID
        self.title = title
        self.database = database
        self.cells = cells
        self.updatedAt = updatedAt
    }
}

public enum DashboardChartKind: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case kpi = "KPI"
    case bar = "Bar"
    case line = "Line"

    public var id: String { rawValue }
}

public enum DashboardAlertComparator: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case none = "None"
    case greaterThan = ">"
    case lessThan = "<"

    public var id: String { rawValue }
}

public struct DashboardTile: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var connectionID: UUID
    public var database: String?
    public var title: String
    public var sql: String
    public var chartKind: DashboardChartKind
    public var refreshSeconds: Int
    public var alertComparator: DashboardAlertComparator
    public var alertThreshold: Double?

    public init(
        id: UUID = UUID(),
        connectionID: UUID,
        database: String? = nil,
        title: String,
        sql: String,
        chartKind: DashboardChartKind = .kpi,
        refreshSeconds: Int = 0,
        alertComparator: DashboardAlertComparator = .none,
        alertThreshold: Double? = nil
    ) {
        self.id = id
        self.connectionID = connectionID
        self.database = database
        self.title = title
        self.sql = sql
        self.chartKind = chartKind
        self.refreshSeconds = refreshSeconds
        self.alertComparator = alertComparator
        self.alertThreshold = alertThreshold
    }
}
