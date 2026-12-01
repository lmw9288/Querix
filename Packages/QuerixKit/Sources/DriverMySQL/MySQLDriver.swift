import Foundation
import ForgeLogBridge
import Logging
import MySQLNIO
import NIOCore
import NIOPosix
import NIOSSL
import QuerixCore

public struct MySQLDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .mysql
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: true,
        supportsSchemas: false,
        supportsTransactions: true,
        supportsQueryCancellation: true
    )
    public let dialect: any SQLDialect = MySQLDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password, sshSecret: nil)
    }

    public func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .mysql else {
            throw DatabaseError.invalidConfiguration("Expected MySQL profile.")
        }
        let host = (profile.host ?? "localhost").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw DatabaseError.invalidConfiguration("MySQL host cannot be empty.")
        }
        let port = profile.port ?? DatabaseKind.mysql.defaultPort ?? 3306
        let username = (profile.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw DatabaseError.invalidConfiguration("MySQL username cannot be empty.")
        }

        var tunnel: SSHTunnel?
        let connectHost: String
        let connectPort: Int

        if let sshConfig = profile.sshTunnel, sshConfig.isEnabled {
            let openedTunnel = try await SSHTunnel.open(
                config: sshConfig,
                remoteHost: host,
                remotePort: port,
                secret: sshSecret
            )
            tunnel = openedTunnel
            connectHost = "127.0.0.1"
            connectPort = openedTunnel.localPort
        } else {
            connectHost = host
            connectPort = port
        }

        do {
            let conn = try await Self.openRawConnection(
                connectHost: connectHost,
                connectPort: connectPort,
                tlsServerHostname: host,
                profile: profile,
                password: password
            )
            return MySQLDriverConnection(
                profile: profile,
                password: password,
                connectHost: connectHost,
                connectPort: connectPort,
                tlsServerHostname: host,
                connection: conn,
                tunnel: tunnel
            )
        } catch {
            if let tunnel {
                await tunnel.close()
            }
            throw DatabaseError.connectionFailed(error.localizedDescription)
        }
    }

    fileprivate static func openRawConnection(
        connectHost: String,
        connectPort: Int,
        tlsServerHostname: String,
        profile: ConnectionProfile,
        password: String?
    ) async throws -> MySQLConnection {
        let address = try SocketAddress.makeAddressResolvingHost(connectHost, port: connectPort)
        let tlsConfig = try TLSConfigBuilder.makeConfiguration(for: profile)
        let logger = Logger(label: "com.querix.mysql") { label in
            ForgeSwiftLogHandler(label: label, category: "MySQLNIO")
        }
        let eventLoop = MultiThreadedEventLoopGroup.singleton.any()
        let username = (profile.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        AppLogger.shared.info("DriverMySQL", "Connecting to \(connectHost):\(connectPort) db=\(profile.databaseName ?? "<default>") ssl=\(profile.effectiveSSLMode.rawValue)")
        let conn = try await MySQLConnection.connect(
            to: address,
            username: username,
            database: profile.databaseName ?? "",
            password: password,
            tlsConfiguration: tlsConfig,
            serverHostname: profile.effectiveSSLMode != .disable ? tlsServerHostname : nil,
            logger: logger,
            on: eventLoop
        ).get()
        do {
            if profile.isReadOnly {
                let cmd = SafeMySQLTextQueryCommand(sql: "SET SESSION TRANSACTION READ ONLY;")
                _ = try await conn.send(cmd, logger: logger).get()
            }
        } catch {
            try? await conn.close().get()
            throw error
        }
        if let timeoutSec = profile.queryTimeoutSeconds, timeoutSec > 0 {
            let cmd = SafeMySQLTextQueryCommand(sql: "SET SESSION max_execution_time = \(timeoutSec * 1000);")
            _ = try? await conn.send(cmd, logger: logger).get()
        }
        return conn
    }
}

public actor MySQLDriverConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = MySQLDialect()

    private let password: String?
    private let connectHost: String
    private let connectPort: Int
    private let tlsServerHostname: String
    private var connection: MySQLConnection?
    private var tunnel: SSHTunnel?
    private var isExplicitlyClosed = false
    private var activeQueryTask: Task<QueryResult, Error>?
    private var columnCache: [String: (columns: [ColumnMetadata], cachedAt: Date)] = [:]
    private var rowCountCache: [String: (count: Int64, cachedAt: Date)] = [:]
    private let rowCountCacheTTL: TimeInterval = 3

    init(
        profile: ConnectionProfile,
        password: String?,
        connectHost: String,
        connectPort: Int,
        tlsServerHostname: String,
        connection: MySQLConnection,
        tunnel: SSHTunnel?
    ) {
        self.profile = profile
        self.password = password
        self.connectHost = connectHost
        self.connectPort = connectPort
        self.tlsServerHostname = tlsServerHostname
        self.connection = connection
        self.tunnel = tunnel
    }

    public func testConnection() async throws {
        _ = try await executeInternal(sql: "SELECT 1;")
    }

    public func listDatabases() async throws -> [String] {
        let res = try await executeInternal(sql: "SHOW DATABASES;")
        return res.rows.compactMap { row in
            guard let first = row.first, case .text(let name) = first else { return nil }
            return name
        }
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let schemaFilter: String
        if let db = database ?? profile.databaseName, !db.isEmpty {
            schemaFilter = "TABLE_SCHEMA = \(dialect.formatLiteral(.text(db)))"
        } else {
            schemaFilter = "TABLE_SCHEMA = DATABASE()"
        }

        let sql = """
        SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE
        FROM information_schema.TABLES
        WHERE \(schemaFilter)
        ORDER BY TABLE_TYPE, TABLE_NAME;
        """
        let tableRes = try await executeInternal(sql: sql)
        var objects: [DatabaseObjectSummary] = tableRes.rows.compactMap { row in
            guard row.count >= 3 else { return nil }
            let schema = row[0].displayText
            let name = row[1].displayText
            let kind: TableObjectKind = row[2].displayText.uppercased().contains("VIEW") ? .view : .table
            return DatabaseObjectSummary(schema: schema, name: name, kind: kind)
        }

        let idxSQL = """
        SELECT DISTINCT INDEX_NAME, TABLE_NAME
        FROM information_schema.STATISTICS
        WHERE \(schemaFilter)
          AND INDEX_NAME != 'PRIMARY'
        ORDER BY TABLE_NAME, INDEX_NAME;
        """
        if let idxRes = try? await executeInternal(sql: idxSQL) {
            for row in idxRes.rows {
                guard row.count >= 2 else { continue }
                objects.append(
                    DatabaseObjectSummary(
                        schema: database ?? profile.databaseName,
                        name: "\(row[1].displayText).\(row[0].displayText)",
                        kind: .index
                    )
                )
            }
        }

        let dbName = database ?? profile.databaseName
        let trigFilter: String = {
            if let dbName, !dbName.isEmpty {
                return "TRIGGER_SCHEMA = \(dialect.formatLiteral(.text(dbName)))"
            }
            return "TRIGGER_SCHEMA = DATABASE()"
        }()
        let trigSQL = """
        SELECT TRIGGER_SCHEMA, TRIGGER_NAME, EVENT_OBJECT_TABLE, ACTION_TIMING, EVENT_MANIPULATION
        FROM information_schema.TRIGGERS
        WHERE \(trigFilter)
        ORDER BY TRIGGER_NAME;
        """
        if let trigRes = try? await executeInternal(sql: trigSQL) {
            for row in trigRes.rows where row.count >= 5 {
                let schema = row[0].displayText
                let name = row[1].displayText
                let detail = "\(row[2].displayText) (\(row[3].displayText) \(row[4].displayText))"
                objects.append(DatabaseObjectSummary(schema: schema, name: name, kind: .trigger, detail: detail))
            }
        }

        let routineFilter: String = {
            if let dbName, !dbName.isEmpty {
                return "ROUTINE_SCHEMA = \(dialect.formatLiteral(.text(dbName)))"
            }
            return "ROUTINE_SCHEMA = DATABASE()"
        }()
        let routineSQL = """
        SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE
        FROM information_schema.ROUTINES
        WHERE \(routineFilter)
        ORDER BY ROUTINE_TYPE, ROUTINE_NAME;
        """
        if let routineRes = try? await executeInternal(sql: routineSQL) {
            for row in routineRes.rows where row.count >= 3 {
                let schema = row[0].displayText
                let name = row[1].displayText
                let kind: TableObjectKind = row[2].displayText.uppercased() == "PROCEDURE" ? .procedure : .function
                objects.append(DatabaseObjectSummary(schema: schema, name: name, kind: kind))
            }
        }

        return objects
    }

    public func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String {
        let targetDB = object.schema ?? database ?? profile.databaseName
        let qualified = dialect.qualifiedTableName(table: object.name, schema: targetDB)
        switch object.kind {
        case .table, .view:
            let st = try await describeTable(database: targetDB, table: object.name)
            return st.ddl ?? ""
        case .trigger:
            let res = try await executeInternal(sql: "SHOW CREATE TRIGGER \(qualified);")
            if let row = res.rows.first, row.count >= 3, let ddl = row[2].nonEmptyString {
                return ddl
            }
            return "-- TRIGGER \(object.name)"
        case .function:
            let res = try await executeInternal(sql: "SHOW CREATE FUNCTION \(qualified);")
            if let row = res.rows.first, row.count >= 3, let ddl = row[2].nonEmptyString {
                return ddl
            }
            return "-- FUNCTION \(object.name)"
        case .procedure:
            let res = try await executeInternal(sql: "SHOW CREATE PROCEDURE \(qualified);")
            if let row = res.rows.first, row.count >= 3, let ddl = row[2].nonEmptyString {
                return ddl
            }
            return "-- PROCEDURE \(object.name)"
        case .index:
            return "-- INDEX \(object.name)"
        case .sequence, .enumType, .key:
            return "-- \(object.kind.rawValue.uppercased()) \(object.name)"
        }
    }

    public func fetchLockWaits() async throws -> [LockWaitItem] {
        // Works on MySQL 8.0+ performance_schema.
        let sql = """
        SELECT
            CAST(w.BLOCKING_THREAD_ID AS CHAR),
            COALESCE(b.PROCESSLIST_USER, ''),
            COALESCE(LEFT(b.PROCESSLIST_INFO, 180), ''),
            CAST(w.REQUESTING_THREAD_ID AS CHAR),
            COALESCE(r.PROCESSLIST_USER, ''),
            COALESCE(LEFT(r.PROCESSLIST_INFO, 180), ''),
            'INNODB_DATA_LOCK_WAIT'
        FROM performance_schema.data_lock_waits w
        LEFT JOIN performance_schema.threads b ON b.THREAD_ID = w.BLOCKING_THREAD_ID
        LEFT JOIN performance_schema.threads r ON r.THREAD_ID = w.REQUESTING_THREAD_ID
        LIMIT 50;
        """
        guard let res = try? await executeInternal(sql: sql) else { return [] }
        return res.rows.compactMap { row in
            guard row.count >= 7 else { return nil }
            return LockWaitItem(
                blockingPID: row[0].displayText,
                blockingUser: row[1].displayText,
                blockingQuery: row[2].displayText,
                waitingPID: row[3].displayText,
                waitingUser: row[4].displayText,
                waitingQuery: row[5].displayText,
                lockDetail: row[6].displayText
            )
        }
    }

    public func fetchServerMetrics() async throws -> ServerMetricsSample? {
        let procRes = try await executeInternal(sql: "SHOW FULL PROCESSLIST;")
        let total = procRes.rows.count
        var active = 0
        var waiting = 0
        for row in procRes.rows where row.count >= 7 {
            let cmd = row[4].displayText.lowercased()
            let state = row[6].displayText.lowercased()
            if cmd != "sleep" { active += 1 }
            if state.contains("lock") || state.contains("wait") { waiting += 1 }
        }
        return ServerMetricsSample(activeSessions: active, waitingSessions: waiting, totalSessions: total)
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let targetDB = database ?? profile.databaseName
        let schemaFilter: String
        if let db = targetDB, !db.isEmpty {
            schemaFilter = "TABLE_SCHEMA = \(dialect.formatLiteral(.text(db)))"
        } else {
            schemaFilter = "TABLE_SCHEMA = DATABASE()"
        }

        let sql = """
        SELECT
            TABLE_SCHEMA,
            TABLE_NAME,
            TABLE_TYPE,
            ENGINE,
            TABLE_ROWS,
            DATA_LENGTH,
            INDEX_LENGTH,
            AUTO_INCREMENT,
            TABLE_COLLATION,
            CAST(CREATE_TIME AS CHAR),
            CAST(UPDATE_TIME AS CHAR),
            TABLE_COMMENT
        FROM information_schema.TABLES
        WHERE \(schemaFilter)
        ORDER BY TABLE_TYPE, TABLE_NAME;
        """
        let res = try await executeInternal(sql: sql)

        var columnCounts: [String: Int] = [:]
        let colCountSQL = """
        SELECT TABLE_NAME, COUNT(*)
        FROM information_schema.COLUMNS
        WHERE \(schemaFilter)
        GROUP BY TABLE_NAME;
        """
        if let colRes = try? await executeInternal(sql: colCountSQL) {
            for row in colRes.rows where row.count >= 2 {
                if let name = row[0].nonEmptyString, let cnt = row[1].int64Value {
                    columnCounts[name] = Int(cnt)
                }
            }
        }

        return res.rows.compactMap { row in
            guard row.count >= 12,
                  let name = row[1].nonEmptyString else { return nil }
            let schema = row[0].nonEmptyString
            let kind: TableObjectKind = row[2].displayText.uppercased().contains("VIEW") ? .view : .table
            let dataBytes = row[5].int64Value
            let indexBytes = row[6].int64Value
            let totalBytes: Int64? = {
                if let dataBytes, let indexBytes { return dataBytes + indexBytes }
                return dataBytes ?? indexBytes
            }()
            return TableMetadataSummary(
                database: targetDB ?? schema,
                schema: schema,
                name: name,
                kind: kind,
                engine: row[3].nonEmptyString,
                rowCountEstimate: kind == .view ? nil : row[4].int64Value,
                dataBytes: dataBytes,
                indexBytes: indexBytes,
                totalBytes: totalBytes,
                autoIncrement: row[7].int64Value,
                collation: row[8].nonEmptyString,
                createdAt: row[9].nonEmptyString,
                updatedAt: row[10].nonEmptyString,
                comment: row[11].nonEmptyString,
                columnCount: columnCounts[name]
            )
        }
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        let targetDB = database ?? profile.databaseName
        let dbClause: String = {
            if let targetDB, !targetDB.isEmpty {
                return "TABLE_SCHEMA = \(dialect.formatLiteral(.text(targetDB)))"
            }
            return "TABLE_SCHEMA = DATABASE()"
        }()
        let sql = """
        SELECT TABLE_NAME, COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, COLUMN_DEFAULT
        FROM information_schema.COLUMNS
        WHERE \(dbClause)
        ORDER BY TABLE_NAME, ORDINAL_POSITION;
        """
        let res = try await executeInternal(sql: sql)
        var map: [String: [ColumnMetadata]] = [:]
        for row in res.rows {
            guard row.count >= 6 else { continue }
            let tableName = row[0].displayText
            let isNullable = row[3].displayText.uppercased() == "YES"
            let isPK = row[4].displayText.uppercased() == "PRI"
            let col = ColumnMetadata(
                name: row[1].displayText,
                declaredType: row[2].displayText,
                isNullable: isNullable && !isPK,
                isPrimaryKey: isPK,
                defaultValue: row[5].isNull ? nil : row[5].displayText
            )
            map[tableName, default: []].append(col)
        }
        return map
    }

    public func listAllForeignKeys(database: String?) async throws -> [String: [ForeignKeyMetadata]] {
        let targetDB = database ?? profile.databaseName
        let dbClause: String = {
            if let targetDB, !targetDB.isEmpty {
                return "kcu.TABLE_SCHEMA = \(dialect.formatLiteral(.text(targetDB)))"
            }
            return "kcu.TABLE_SCHEMA = DATABASE()"
        }()
        let sql = """
        SELECT
            kcu.TABLE_NAME,
            kcu.COLUMN_NAME,
            kcu.REFERENCED_TABLE_NAME,
            kcu.REFERENCED_COLUMN_NAME,
            rc.UPDATE_RULE,
            rc.DELETE_RULE
        FROM information_schema.KEY_COLUMN_USAGE kcu
        JOIN information_schema.REFERENTIAL_CONSTRAINTS rc
          ON rc.CONSTRAINT_SCHEMA = kcu.CONSTRAINT_SCHEMA
         AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME
        WHERE \(dbClause)
          AND kcu.REFERENCED_TABLE_NAME IS NOT NULL
        ORDER BY kcu.TABLE_NAME, kcu.ORDINAL_POSITION;
        """
        let res = try await executeInternal(sql: sql)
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

    private func fetchColumnMetadata(database: String?, table: String, forceRefresh: Bool = false) async throws -> [ColumnMetadata] {
        let targetDB = database ?? profile.databaseName
        let cacheKey = "\(targetDB ?? "").\(table)"
        if !forceRefresh,
           let cached = columnCache[cacheKey],
           Date().timeIntervalSince(cached.cachedAt) < 60 {
            return cached.columns
        }
        let dbClause: String = {
            if let targetDB, !targetDB.isEmpty {
                return "TABLE_SCHEMA = \(dialect.formatLiteral(.text(targetDB)))"
            }
            return "TABLE_SCHEMA = DATABASE()"
        }()
        let tableLiteral = dialect.formatLiteral(.text(table))
        let colSQL = """
        SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, COLUMN_DEFAULT
        FROM information_schema.COLUMNS
        WHERE \(dbClause)
          AND TABLE_NAME = \(tableLiteral)
        ORDER BY ORDINAL_POSITION;
        """
        let colRes = try await executeInternal(sql: colSQL)
        let cols: [ColumnMetadata] = colRes.rows.compactMap { row in
            guard row.count >= 5 else { return nil }
            let name = row[0].displayText
            let declaredType = row[1].displayText
            let isNullable = row[2].displayText.uppercased() == "YES"
            let isPK = row[3].displayText.uppercased() == "PRI"
            let defaultVal = row[4].isNull ? nil : row[4].displayText
            return ColumnMetadata(
                name: name,
                declaredType: declaredType,
                isNullable: isNullable && !isPK,
                isPrimaryKey: isPK,
                defaultValue: defaultVal
            )
        }
        columnCache[cacheKey] = (cols, Date())
        return cols
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let targetDB = database ?? profile.databaseName
        let tableLiteral = dialect.formatLiteral(.text(table))
        let columns = try await fetchColumnMetadata(database: targetDB, table: table, forceRefresh: true)

        let qualified = dialect.qualifiedTableName(table: table, schema: targetDB)
        let idxRes = (try? await executeInternal(sql: "SHOW INDEX FROM \(qualified);")) ?? QueryResult(columns: [], rows: [])
        var groupedIndexes: [String: (unique: Bool, cols: [String])] = [:]
        for row in idxRes.rows {
            guard row.count >= 5 else { continue }
            let keyName = row[2].displayText
            let nonUnique = row[1].displayText == "1"
            let colName = row[4].displayText
            var entry = groupedIndexes[keyName] ?? (unique: !nonUnique, cols: [])
            entry.cols.append(colName)
            groupedIndexes[keyName] = entry
        }
        let indexes = groupedIndexes.keys.sorted().map { name in
            let entry = groupedIndexes[name]!
            return IndexMetadata(name: name, isUnique: entry.unique, columns: entry.cols)
        }

        let fkSQL = """
        SELECT
            kcu.COLUMN_NAME,
            kcu.REFERENCED_TABLE_NAME,
            kcu.REFERENCED_COLUMN_NAME,
            rc.UPDATE_RULE,
            rc.DELETE_RULE
        FROM information_schema.KEY_COLUMN_USAGE kcu
        JOIN information_schema.REFERENTIAL_CONSTRAINTS rc
          ON rc.CONSTRAINT_SCHEMA = kcu.CONSTRAINT_SCHEMA
         AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME
        WHERE kcu.TABLE_SCHEMA = \(targetDB.map { dialect.formatLiteral(.text($0)) } ?? "DATABASE()")
          AND kcu.TABLE_NAME = \(tableLiteral)
          AND kcu.REFERENCED_TABLE_NAME IS NOT NULL;
        """
        let fkRes = (try? await executeInternal(sql: fkSQL)) ?? QueryResult(columns: [], rows: [])
        let foreignKeys: [ForeignKeyMetadata] = fkRes.rows.compactMap { row in
            guard row.count >= 5 else { return nil }
            return ForeignKeyMetadata(
                fromColumn: row[0].displayText,
                toTable: row[1].displayText,
                toColumn: row[2].displayText,
                onUpdate: row[3].displayText,
                onDelete: row[4].displayText
            )
        }

        let ddlRes = try? await executeInternal(sql: "SHOW CREATE TABLE \(qualified);")
        let ddl: String? = {
            guard let firstRow = ddlRes?.rows.first, firstRow.count >= 2 else { return nil }
            return firstRow[1].displayText
        }()

        return TableStructure(
            schema: targetDB,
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
        let targetDB = database ?? profile.databaseName
        let columns = try await fetchColumnMetadata(database: targetDB, table: table)
        let pkCols = columns.filter(\.isPrimaryKey).map(\.name)

        let totalCount: Int64?
        let countSQL: String
        if filterSpec.isEmpty {
            // Use O(1) InnoDB table row estimate for unfiltered browsing to avoid multi-second full scans.
            let dbClause: String = {
                if let targetDB, !targetDB.isEmpty {
                    return "TABLE_SCHEMA = \(dialect.formatLiteral(.text(targetDB)))"
                }
                return "TABLE_SCHEMA = DATABASE()"
            }()
            countSQL = """
            SELECT TABLE_ROWS
            FROM information_schema.TABLES
            WHERE \(dbClause)
              AND TABLE_NAME = \(dialect.formatLiteral(.text(table)));
            """
        } else {
            countSQL = dialect.buildCountQuery(table: table, schema: targetDB, filterSpec: filterSpec)
        }
        if let cachedCount = cachedRowCount(for: countSQL) {
            totalCount = cachedCount
        } else if filterSpec.isEmpty {
            let countRes = try? await executeInternal(sql: countSQL)
            let count = countRes?.rows.first?.first.flatMap { cell -> Int64? in
                switch cell {
                case .integer(let n): return n
                case .text(let s): return Int64(s)
                default: return nil
                }
            }
            totalCount = count
            cacheRowCount(count, for: countSQL)
        } else {
            let countRes = try await executeInternal(sql: countSQL)
            let count = countRes.rows.first?.first.flatMap { cell -> Int64? in
                switch cell {
                case .integer(let n): return n
                case .text(let s): return Int64(s)
                default: return nil
                }
            }
            totalCount = count
            cacheRowCount(count, for: countSQL)
        }

        let selectSQL = dialect.buildSelectQuery(
            table: table,
            schema: targetDB,
            filterSpec: filterSpec,
            sorts: sorts,
            page: page
        )
        var result = try await executeInternal(sql: selectSQL)
        let schemaByName = Dictionary(uniqueKeysWithValues: columns.map { ($0.name, $0) })
        result.columns = result.columns.map { schemaByName[$0.name] ?? $0 }
        result.totalRowCount = totalCount
        result.sourceTable = table
        result.primaryKeyColumns = pkCols
        return result
    }

    public func execute(sql: String) async throws -> QueryResult {
        let isMutating = SQLSafetyAnalyzer.analyze(sql).isMutating
        if profile.isReadOnly && isMutating {
            throw DatabaseError.readOnlyConnection
        }
        let res = try await executeInternal(sql: sql)
        if isMutating {
            rowCountCache.removeAll()
        }
        let upper = sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("ALTER ") || upper.hasPrefix("CREATE ") || upper.hasPrefix("DROP ") {
            columnCache.removeAll()
        }
        return res
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        guard !statements.isEmpty else { return 0 }
        if profile.isReadOnly {
            for stmt in statements where SQLSafetyAnalyzer.analyze(stmt).isMutating {
                throw DatabaseError.readOnlyConnection
            }
        }

        var affected = 0
        if inTransaction {
            _ = try await executeInternal(sql: "START TRANSACTION;")
        }
        do {
            for stmt in statements {
                let res = try await executeInternal(sql: stmt)
                affected += res.affectedRows
            }
            if inTransaction {
                _ = try await executeInternal(sql: "COMMIT;")
            }
            columnCache.removeAll()
            rowCountCache.removeAll()
            return affected
        } catch {
            if inTransaction {
                _ = try? await executeInternal(sql: "ROLLBACK;")
            }
            throw error
        }
    }

    public func cancelCurrentQuery() async {
        activeQueryTask?.cancel()
    }

    public func close() async {
        isExplicitlyClosed = true
        activeQueryTask?.cancel()
        activeQueryTask = nil
        if let connection {
            try? await connection.close().get()
            self.connection = nil
        }
        if let tunnel {
            await tunnel.close()
            self.tunnel = nil
        }
    }

    private func executeInternal(sql: String) async throws -> QueryResult {
        guard !isExplicitlyClosed else {
            throw DatabaseError.closed
        }

        do {
            return try await runOnce(sql: sql)
        } catch MySQLError.closed {
            AppLogger.shared.warning("DriverMySQL", "Connection closed during query; attempting transparent reconnect")
            try await reconnect()
            return try await runOnce(sql: sql)
        } catch DatabaseError.closed {
            AppLogger.shared.warning("DriverMySQL", "Database closed during query; attempting transparent reconnect")
            try await reconnect()
            return try await runOnce(sql: sql)
        } catch is CancellationError {
            AppLogger.shared.info("DriverMySQL", "Query cancelled")
            throw DatabaseError.cancelled
        } catch {
            let statement = sql.split(whereSeparator: \.isWhitespace).first.map(String.init)?.uppercased() ?? "UNKNOWN"
            AppLogger.shared.error(
                "DriverMySQL",
                "Query failed (statement=\(statement), sqlBytes=\(sql.utf8.count)): \(error.localizedDescription)"
            )
            throw DatabaseError.queryFailed(error.localizedDescription)
        }
    }

    private func reconnect() async throws {
        guard !isExplicitlyClosed else {
            throw DatabaseError.closed
        }
        if let old = connection {
            try? await old.close().get()
            connection = nil
        }
        connection = try await MySQLDriver.openRawConnection(
            connectHost: connectHost,
            connectPort: connectPort,
            tlsServerHostname: tlsServerHostname,
            profile: profile,
            password: password
        )
    }

    private func runOnce(sql: String) async throws -> QueryResult {
        if connection == nil || connection?.isClosed == true {
            try await reconnect()
        }
        guard let connection else {
            throw DatabaseError.closed
        }

        let task = Task<QueryResult, Error> {
            let start = CFAbsoluteTimeGetCurrent()
            let command = SafeMySQLTextQueryCommand(sql: sql)
            try await connection.send(command, logger: connection.logger).get()
            try Task.checkCancellation()

            let mysqlRows = command.rows
            var columns: [ColumnMetadata] = []
            if !command.columns.isEmpty {
                columns = command.columns.map { colDef in
                    ColumnMetadata(name: colDef.name, declaredType: String(describing: colDef.columnType))
                }
            }

            let rows: [[CellValue]] = mysqlRows.map { row in
                zip(row.columnDefinitions, row.values).map { colDef, buffer in
                    decodeCell(column: colDef, buffer: buffer, format: row.format)
                }
            }

            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return QueryResult(
                columns: columns,
                rows: rows,
                affectedRows: Int(command.affectedRows),
                executionTimeMs: elapsedMs,
                executedSQL: sql
            )
        }

        activeQueryTask = task
        defer { activeQueryTask = nil }
        return try await task.value
    }

    private func decodeCell(
        column: MySQLProtocol.ColumnDefinition41,
        buffer: ByteBuffer?,
        format: MySQLData.Format
    ) -> CellValue {
        guard let buffer else { return .null }

        let data = MySQLData(
            type: column.columnType,
            format: format,
            buffer: buffer,
            isUnsigned: column.flags.contains(.COLUMN_UNSIGNED)
        )

        switch column.columnType {
        case .tiny, .short, .long, .int24, .longlong:
            if column.columnType == .tiny && column.columnLength == 1, let b = data.bool {
                return .boolean(b)
            }
            if let i = data.int64 {
                return .integer(i)
            }
        case .float, .double:
            if let d = data.double {
                return .real(d)
            }
        case .blob, .tinyBlob, .mediumBlob, .longBlob:
            if column.characterSet == .binary,
               let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) {
                return .blob(Data(bytes))
            }
        default:
            break
        }

        if let str = data.string {
            return .text(str)
        }
        if let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) {
            return .blob(Data(bytes))
        }
        return .null
    }

    private func cachedRowCount(for sql: String) -> Int64? {
        guard let cached = rowCountCache[sql] else { return nil }
        guard Date().timeIntervalSince(cached.cachedAt) < rowCountCacheTTL else {
            rowCountCache.removeValue(forKey: sql)
            return nil
        }
        return cached.count
    }

    private func cacheRowCount(_ count: Int64?, for sql: String) {
        guard let count else { return }
        let now = Date()
        rowCountCache = rowCountCache.filter { now.timeIntervalSince($0.value.cachedAt) < rowCountCacheTTL }
        if rowCountCache.count >= 64,
           let oldestKey = rowCountCache.min(by: { $0.value.cachedAt < $1.value.cachedAt })?.key {
            rowCountCache.removeValue(forKey: oldestKey)
        }
        rowCountCache[sql] = (count, now)
    }
}

/// Custom COM_QUERY command that properly handles both CLIENT_DEPRECATE_EOF and legacy EOF packets,
/// plus MySQL 8.0 collations > 255 in ColumnDefinition41.
final class SafeMySQLTextQueryCommand: MySQLCommand, @unchecked Sendable {
    enum State {
        case ready
        case columns(remaining: Int, expectingEOF: Bool)
        case columnsEOF
        case rows
        case done
    }

    let sql: String
    var state: State = .ready
    var columns: [MySQLProtocol.ColumnDefinition41] = []
    var rows: [MySQLRow] = []
    var affectedRows: UInt64 = 0

    init(sql: String) {
        self.sql = sql
    }

    func activate(capabilities: MySQLProtocol.CapabilityFlags) throws -> MySQLCommandState {
        try MySQLCommandState(
            response: [.encode(MySQLProtocol.COM_QUERY(query: sql), capabilities: capabilities)]
        )
    }

    func handle(packet: inout MySQLPacket, capabilities: MySQLProtocol.CapabilityFlags) throws -> MySQLCommandState {
        guard !packet.isError else {
            state = .done
            let errPacket = try packet.decode(MySQLProtocol.ERR_Packet.self, capabilities: capabilities)
            let err: Error
            switch errPacket.errorCode {
            case .DUP_ENTRY:
                err = MySQLError.duplicateEntry(errPacket.errorMessage)
            case .PARSE_ERROR:
                err = MySQLError.invalidSyntax(errPacket.errorMessage)
            default:
                err = MySQLError.server(errPacket)
            }
            return MySQLCommandState(done: true, resetSequence: true, error: err)
        }

        switch state {
        case .ready:
            if packet.isOK {
                if let ok = try? packet.decode(MySQLProtocol.OK_Packet.self, capabilities: capabilities) {
                    affectedRows = ok.affectedRows
                }
                state = .done
                return MySQLCommandState(done: true, resetSequence: true)
            }
            let response = try packet.decode(MySQLProtocol.COM_QUERY_Response.self, capabilities: capabilities)
            if response.columnCount == 0 {
                state = .done
                return MySQLCommandState(done: true, resetSequence: true)
            }
            let expectingColumnsEOF = !capabilities.contains(.CLIENT_DEPRECATE_EOF)
            state = .columns(remaining: Int(response.columnCount), expectingEOF: expectingColumnsEOF)
            return MySQLCommandState()

        case .columns(let remaining, let expectingEOF):
            let column = try decodeColumnDefinitionSafely(from: &packet, capabilities: capabilities)
            columns.append(column)
            if remaining <= 1 {
                state = expectingEOF ? .columnsEOF : .rows
            } else {
                state = .columns(remaining: remaining - 1, expectingEOF: expectingEOF)
            }
            return MySQLCommandState()

        case .columnsEOF:
            if packet.isEOF {
                state = .rows
                return MySQLCommandState()
            }
            state = .rows
            return try handleRowPacket(packet: &packet)

        case .rows:
            return try handleRowPacket(packet: &packet)

        case .done:
            throw MySQLError.protocolError
        }
    }

    private func handleRowPacket(packet: inout MySQLPacket) throws -> MySQLCommandState {
        if packet.isEOF {
            state = .done
            return MySQLCommandState(done: true, resetSequence: true)
        }
        let data = try MySQLProtocol.TextResultSetRow.decode(from: &packet, columnCount: columns.count)
        rows.append(
            MySQLRow(
                format: .text,
                columnDefinitions: columns,
                values: data.values
            )
        )
        return MySQLCommandState()
    }

    private func decodeColumnDefinitionSafely(
        from packet: inout MySQLPacket,
        capabilities: MySQLProtocol.CapabilityFlags
    ) throws -> MySQLProtocol.ColumnDefinition41 {
        var probe = packet.payload
        for _ in 0..<6 {
            _ = probe.skipMySQLLenEncBytes()
        }
        if let fixedLen = probe.readMySQLLenEncInteger(), fixedLen == 0x0c {
            _ = probe.readInteger(endianness: .little, as: UInt8.self)
            let highByteIndex = probe.readerIndex
            if let highByte = probe.getInteger(at: highByteIndex, as: UInt8.self), highByte != 0 {
                var patched = packet
                patched.payload.setInteger(UInt8(0), at: highByteIndex)
                return try patched.decode(MySQLProtocol.ColumnDefinition41.self, capabilities: capabilities)
            }
        }
        return try packet.decode(MySQLProtocol.ColumnDefinition41.self, capabilities: capabilities)
    }
}

private extension ByteBuffer {
    mutating func readMySQLLenEncInteger() -> UInt64? {
        guard let first = readInteger(endianness: .little, as: UInt8.self) else { return nil }
        switch first {
        case 0..<0xFB:
            return UInt64(first)
        case 0xFC:
            return readInteger(endianness: .little, as: UInt16.self).map(UInt64.init)
        case 0xFD:
            guard let b0 = readInteger(endianness: .little, as: UInt8.self),
                  let b1 = readInteger(endianness: .little, as: UInt8.self),
                  let b2 = readInteger(endianness: .little, as: UInt8.self) else { return nil }
            return UInt64(b0) | (UInt64(b1) << 8) | (UInt64(b2) << 16)
        case 0xFE:
            return readInteger(endianness: .little, as: UInt64.self)
        default:
            return nil
        }
    }

    mutating func skipMySQLLenEncBytes() -> Bool {
        guard let len = readMySQLLenEncInteger() else { return false }
        let count = Int(len)
        guard readableBytes >= count else { return false }
        moveReaderIndex(forwardBy: count)
        return true
    }
}
