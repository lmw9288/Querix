import Foundation
import SQLite3
import TableForgeCore

private final class SQLiteHandleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var dbPointer: OpaquePointer?

    init(_ pointer: OpaquePointer) {
        self.dbPointer = pointer
    }

    deinit {
        close()
    }

    var pointer: OpaquePointer? {
        lock.lock()
        defer { lock.unlock() }
        return dbPointer
    }

    func interrupt() {
        lock.lock()
        let ptr = dbPointer
        lock.unlock()
        if let ptr {
            sqlite3_interrupt(ptr)
        }
    }

    func close() {
        lock.lock()
        let ptr = dbPointer
        dbPointer = nil
        lock.unlock()
        if let ptr {
            sqlite3_close_v2(ptr)
        }
    }
}

public struct SQLiteDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .sqlite
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: false,
        supportsSchemas: false,
        supportsTransactions: true,
        supportsQueryCancellation: true
    )
    public let dialect: any SQLDialect = SQLiteDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .sqlite else {
            throw DatabaseError.invalidConfiguration("Expected SQLite profile.")
        }
        let path = (profile.filePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            throw DatabaseError.invalidConfiguration("SQLite file path cannot be empty.")
        }
        return try SQLiteConnection(profile: profile, path: path)
    }
}

public actor SQLiteConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = SQLiteDialect()

    private let handleBox: SQLiteHandleBox

    init(profile: ConnectionProfile, path: String) throws {
        self.profile = profile
        var pointer: OpaquePointer?
        let flags: Int32
        if profile.isReadOnly {
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        } else {
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        }

        let rc = sqlite3_open_v2(path, &pointer, flags, nil)
        guard rc == SQLITE_OK, let opened = pointer else {
            let message = pointer.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open SQLite database."
            if let pointer { sqlite3_close(pointer) }
            throw DatabaseError.connectionFailed(message)
        }

        self.handleBox = SQLiteHandleBox(opened)
        sqlite3_busy_timeout(opened, 3000)
        // Enable foreign keys by default for standard relational behavior.
        sqlite3_exec(opened, "PRAGMA foreign_keys = ON;", nil, nil, nil)
        if profile.isReadOnly {
            sqlite3_exec(opened, "PRAGMA query_only = ON;", nil, nil, nil)
        }
    }

    public func testConnection() async throws {
        _ = try executeInternal(sql: "SELECT 1;")
    }

    public func listDatabases() async throws -> [String] {
        let result = try executeInternal(sql: "PRAGMA database_list;")
        let names = result.rows.compactMap { row -> String? in
            guard row.count > 1, case .text(let name) = row[1] else { return nil }
            return name
        }
        return names.isEmpty ? ["main"] : names
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let sql = """
        SELECT name, type, tbl_name
        FROM sqlite_master
        WHERE type IN ('table', 'view', 'index', 'trigger')
          AND name NOT LIKE 'sqlite_%'
        ORDER BY CASE type WHEN 'table' THEN 0 WHEN 'view' THEN 1 WHEN 'trigger' THEN 2 ELSE 3 END, name ASC;
        """
        let result = try executeInternal(sql: sql)
        return result.rows.compactMap { row in
            guard row.count >= 2,
                  case .text(let name) = row[0],
                  case .text(let typeStr) = row[1] else { return nil }
            let kind: TableObjectKind
            switch typeStr.lowercased() {
            case "table": kind = .table
            case "view": kind = .view
            case "trigger": kind = .trigger
            default: kind = .index
            }
            let detail: String? = row.count >= 3 ? row[2].nonEmptyString : nil
            return DatabaseObjectSummary(schema: database ?? "main", name: name, kind: kind, detail: detail)
        }
    }

    public func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String {
        if object.kind == .table || object.kind == .view {
            let st = try await describeTable(database: database, table: object.name)
            if let ddl = st.ddl, !ddl.isEmpty { return ddl }
        }
        let sql = "SELECT sql FROM sqlite_master WHERE name = \(dialect.formatLiteral(.text(object.name))) LIMIT 1;"
        let res = try executeInternal(sql: sql)
        if let ddl = res.rows.first?.first?.nonEmptyString {
            return ddl
        }
        return "-- \(object.kind.rawValue.uppercased()) \(object.name)"
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let sql = """
        SELECT name, type, sql
        FROM sqlite_master
        WHERE type IN ('table', 'view')
          AND name NOT LIKE 'sqlite_%'
        ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END, name ASC;
        """
        let result = try executeInternal(sql: sql)

        var sizesByTable: [String: Int64] = [:]
        var indexSizesByTable: [String: Int64] = [:]
        var hasDbStat = false
        if let dbStatRes = try? executeInternal(sql: "SELECT name, SUM(pgsize) FROM dbstat GROUP BY name;") {
            hasDbStat = true
            for row in dbStatRes.rows where row.count >= 2 {
                if let name = row[0].nonEmptyString, let bytes = row[1].int64Value {
                    sizesByTable[name] = bytes
                }
            }
            if let idxStatRes = try? executeInternal(sql: """
                SELECT m.tbl_name, SUM(d.pgsize)
                FROM sqlite_master m
                JOIN dbstat d ON d.name = m.name
                WHERE m.type = 'index'
                GROUP BY m.tbl_name;
                """) {
                for row in idxStatRes.rows where row.count >= 2 {
                    if let tableName = row[0].nonEmptyString, let bytes = row[1].int64Value {
                        indexSizesByTable[tableName] = bytes
                    }
                }
            }
        }

        let targetDB = database ?? "main"
        return result.rows.compactMap { row in
            guard row.count >= 3, let name = row[0].nonEmptyString else { return nil }
            let typeStr = row[1].displayText.lowercased()
            let kind: TableObjectKind = (typeStr == "view") ? .view : .table
            let quoted = dialect.quoteIdentifier(name)

            let columnCount: Int? = {
                guard let info = try? executeInternal(sql: "PRAGMA table_info(\(quoted));") else { return nil }
                return info.rows.count
            }()

            let rowCount: Int64? = {
                guard kind == .table else { return nil }
                if let cntRes = try? executeInternal(sql: "SELECT COUNT(*) FROM \(quoted);"),
                   let first = cntRes.rows.first?.first {
                    return first.int64Value
                }
                return nil
            }()

            let dataBytes: Int64? = (kind == .table && hasDbStat) ? (sizesByTable[name] ?? 0) : nil
            let indexBytes: Int64? = (kind == .table && hasDbStat) ? (indexSizesByTable[name] ?? 0) : nil
            let totalBytes: Int64? = {
                if let dataBytes, let indexBytes { return dataBytes + indexBytes }
                return dataBytes ?? indexBytes
            }()

            return TableMetadataSummary(
                database: targetDB,
                schema: targetDB,
                name: name,
                kind: kind,
                engine: "SQLite",
                rowCountEstimate: rowCount,
                dataBytes: dataBytes,
                indexBytes: indexBytes,
                totalBytes: totalBytes,
                comment: nil,
                columnCount: columnCount
            )
        }
    }

    public func listAllForeignKeys(database: String?) async throws -> [String: [ForeignKeyMetadata]] {
        let sql = """
        SELECT m.name, fk."from", fk."table", fk."to", fk.on_update, fk.on_delete
        FROM sqlite_master m
        JOIN pragma_foreign_key_list(m.name) fk
        WHERE m.type = 'table'
          AND m.name NOT LIKE 'sqlite_%'
        ORDER BY m.name;
        """
        let res = (try? executeInternal(sql: sql)) ?? QueryResult(columns: [], rows: [])
        var map: [String: [ForeignKeyMetadata]] = [:]
        for row in res.rows where row.count >= 6 {
            let table = row[0].displayText
            let fk = ForeignKeyMetadata(
                fromColumn: row[1].displayText,
                toTable: row[2].displayText,
                toColumn: row[3].displayText,
                onUpdate: row[4].displayText,
                onDelete: row[5].displayText
            )
            map[table, default: []].append(fk)
        }
        return map
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let quoted = dialect.quoteIdentifier(table)
        let columnsResult = try executeInternal(sql: "PRAGMA table_info(\(quoted));")

        var pkPairs: [(order: Int64, name: String)] = []
        let columns: [ColumnMetadata] = columnsResult.rows.compactMap { row in
            guard row.count >= 6, case .text(let name) = row[1] else { return nil }
            let typeStr: String = {
                if case .text(let t) = row[2] { return t }
                return ""
            }()
            let notNull: Bool = {
                if case .integer(let v) = row[3] { return v != 0 }
                return false
            }()
            let defaultVal: String? = {
                switch row[4] {
                case .null: return nil
                case .text(let s): return s
                case .integer(let i): return String(i)
                case .real(let r): return String(r)
                case .boolean(let b): return b ? "1" : "0"
                case .blob: return "<BLOB>"
                }
            }()
            let pkOrder: Int64 = {
                if case .integer(let p) = row[5] { return p }
                return 0
            }()
            if pkOrder > 0 {
                pkPairs.append((pkOrder, name))
            }
            return ColumnMetadata(
                name: name,
                declaredType: typeStr,
                isNullable: !notNull && pkOrder == 0,
                isPrimaryKey: pkOrder > 0,
                defaultValue: defaultVal
            )
        }

        let indexListResult = try executeInternal(sql: "PRAGMA index_list(\(quoted));")
        var indexes: [IndexMetadata] = []
        for row in indexListResult.rows {
            guard row.count >= 3, case .text(let indexName) = row[1] else { continue }
            let isUnique: Bool = {
                if case .integer(let u) = row[2] { return u != 0 }
                return false
            }()
            let indexInfo = try executeInternal(sql: "PRAGMA index_info(\(dialect.quoteIdentifier(indexName)));")
            let indexCols = indexInfo.rows.compactMap { infoRow -> String? in
                guard infoRow.count >= 3, case .text(let colName) = infoRow[2] else { return nil }
                return colName
            }
            let ddlRes = try executeInternal(
                sql: "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = \(dialect.formatLiteral(.text(indexName)));"
            )
            let indexDDL: String? = {
                if let first = ddlRes.rows.first?.first, case .text(let s) = first { return s }
                return nil
            }()
            indexes.append(IndexMetadata(name: indexName, isUnique: isUnique, columns: indexCols, ddl: indexDDL))
        }

        let fkListResult = try executeInternal(sql: "PRAGMA foreign_key_list(\(quoted));")
        let foreignKeys: [ForeignKeyMetadata] = fkListResult.rows.compactMap { row in
            guard row.count >= 7,
                  case .text(let toTable) = row[2],
                  case .text(let fromCol) = row[3],
                  case .text(let toCol) = row[4] else { return nil }
            let onUpdate = (row[5].isNull ? "NO ACTION" : row[5].displayText)
            let onDelete = (row[6].isNull ? "NO ACTION" : row[6].displayText)
            return ForeignKeyMetadata(
                fromColumn: fromCol,
                toTable: toTable,
                toColumn: toCol,
                onUpdate: onUpdate,
                onDelete: onDelete
            )
        }

        let ddlRes = try executeInternal(
            sql: "SELECT sql FROM sqlite_master WHERE type IN ('table', 'view') AND name = \(dialect.formatLiteral(.text(table)));"
        )
        let ddl: String? = {
            if let first = ddlRes.rows.first?.first, case .text(let s) = first { return s }
            return nil
        }()

        return TableStructure(
            schema: database ?? "main",
            name: table,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            ddl: ddl
        )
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

    public func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sorts: [TableSortOrder],
        filterSpec: TableFilterSpec
    ) async throws -> QueryResult {
        let structure = try await describeTable(database: database, table: table)
        let pkCols = structure.columns.filter(\.isPrimaryKey).map(\.name)

        let countSQL = dialect.buildCountQuery(table: table, schema: nil, filterSpec: filterSpec)
        let countRes = try executeInternal(sql: countSQL)
        let totalCount: Int64? = {
            if let first = countRes.rows.first?.first, case .integer(let n) = first {
                return n
            }
            return nil
        }()

        let selectSQL = dialect.buildSelectQuery(
            table: table,
            schema: nil,
            filterSpec: filterSpec,
            sorts: sorts,
            page: page
        )
        var result = try executeInternal(sql: selectSQL)
        // Enrich column metadata with full table schema details when columns match.
        let schemaByName = Dictionary(uniqueKeysWithValues: structure.columns.map { ($0.name, $0) })
        result.columns = result.columns.map { col in
            schemaByName[col.name] ?? col
        }
        result.totalRowCount = totalCount
        result.sourceTable = table
        result.primaryKeyColumns = pkCols
        return result
    }

    public func execute(sql: String) async throws -> QueryResult {
        if profile.isReadOnly && SQLSafetyAnalyzer.analyze(sql).isMutating {
            throw DatabaseError.readOnlyConnection
        }
        return try executeInternal(sql: sql)
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        guard !statements.isEmpty else { return 0 }
        if profile.isReadOnly {
            for stmt in statements where SQLSafetyAnalyzer.analyze(stmt).isMutating {
                throw DatabaseError.readOnlyConnection
            }
        }

        var totalAffected = 0
        if inTransaction {
            _ = try executeInternal(sql: "BEGIN TRANSACTION;")
        }
        do {
            for stmt in statements {
                let res = try executeInternal(sql: stmt)
                totalAffected += res.affectedRows
            }
            if inTransaction {
                _ = try executeInternal(sql: "COMMIT;")
            }
            return totalAffected
        } catch {
            if inTransaction {
                _ = try? executeInternal(sql: "ROLLBACK;")
            }
            throw error
        }
    }

    nonisolated public func cancelCurrentQuery() async {
        handleBox.interrupt()
    }

    public func close() async {
        handleBox.close()
    }

    private func executeInternal(sql: String) throws -> QueryResult {
        guard let db = handleBox.pointer else {
            throw DatabaseError.closed
        }

        let start = CFAbsoluteTimeGetCurrent()
        var stmt: OpaquePointer?
        let prepRc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRc == SQLITE_OK, let statement = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DatabaseError.queryFailed(msg)
        }
        defer { sqlite3_finalize(statement) }

        let columnCount = Int(sqlite3_column_count(statement))
        var columns: [ColumnMetadata] = []
        columns.reserveCapacity(columnCount)
        for idx in 0..<columnCount {
            let cIdx = Int32(idx)
            let name = sqlite3_column_name(statement, cIdx).map { String(cString: $0) } ?? "col_\(idx)"
            let declType = sqlite3_column_decltype(statement, cIdx).map { String(cString: $0) } ?? ""
            columns.append(ColumnMetadata(name: name, declaredType: declType))
        }

        var rows: [[CellValue]] = []
        while true {
            let stepRc = sqlite3_step(statement)
            if stepRc == SQLITE_ROW {
                var row: [CellValue] = []
                row.reserveCapacity(columnCount)
                for idx in 0..<columnCount {
                    row.append(extractValue(from: statement, index: Int32(idx), declaredType: columns[idx].declaredType))
                }
                rows.append(row)
            } else if stepRc == SQLITE_DONE {
                break
            } else if stepRc == SQLITE_INTERRUPT {
                throw DatabaseError.cancelled
            } else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DatabaseError.queryFailed(msg)
            }
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let changes = columnCount == 0 ? Int(sqlite3_changes(db)) : 0
        return QueryResult(
            columns: columns,
            rows: rows,
            affectedRows: changes,
            executionTimeMs: elapsedMs,
            executedSQL: sql
        )
    }

    private func extractValue(from statement: OpaquePointer, index: Int32, declaredType: String) -> CellValue {
        let colType = sqlite3_column_type(statement, index)
        switch colType {
        case SQLITE_NULL:
            return .null
        case SQLITE_INTEGER:
            let val = sqlite3_column_int64(statement, index)
            if declaredType.uppercased().contains("BOOL") {
                return .boolean(val != 0)
            }
            return .integer(val)
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            if let cStr = sqlite3_column_text(statement, index) {
                return .text(String(cString: cStr))
            }
            return .text("")
        case SQLITE_BLOB:
            let byteCount = Int(sqlite3_column_bytes(statement, index))
            if byteCount > 0, let bytes = sqlite3_column_blob(statement, index) {
                return .blob(Data(bytes: bytes, count: byteCount))
            }
            return .blob(Data())
        default:
            return .null
        }
    }
}
