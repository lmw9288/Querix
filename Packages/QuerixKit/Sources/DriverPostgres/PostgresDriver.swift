import Foundation
import ForgeLogBridge
import Logging
import NIOSSL
import PostgresNIO
import QuerixCore

public struct PostgresDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .postgresql
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: true,
        supportsSchemas: true,
        supportsTransactions: true,
        supportsQueryCancellation: true
    )
    public let dialect: any SQLDialect = PostgresDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password, sshSecret: nil)
    }

    public func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .postgresql else {
            throw DatabaseError.invalidConfiguration("Expected PostgreSQL profile.")
        }
        let host = (profile.host ?? "localhost").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw DatabaseError.invalidConfiguration("PostgreSQL host cannot be empty.")
        }
        let port = profile.port ?? DatabaseKind.postgresql.defaultPort ?? 5432
        let username = (profile.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw DatabaseError.invalidConfiguration("PostgreSQL username cannot be empty.")
        }

        var tunnel: SSHTunnel?
        var openedConnection: PostgresConnection?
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
            let tlsMode: PostgresConnection.Configuration.TLS
            if let tlsConfig = try TLSConfigBuilder.makeConfiguration(for: profile) {
                let sslContext = try NIOSSLContext(configuration: tlsConfig)
                if profile.effectiveSSLMode == .prefer {
                    tlsMode = .prefer(sslContext)
                } else {
                    tlsMode = .require(sslContext)
                }
            } else {
                tlsMode = .disable
            }

            var config = PostgresConnection.Configuration(
                host: connectHost,
                port: connectPort,
                username: username,
                password: password,
                database: profile.databaseName,
                tls: tlsMode
            )
            if profile.effectiveSSLMode != .disable {
                config.options.tlsServerName = host
            }

            let logger = Logger(label: "com.querix.postgres") { label in
                ForgeSwiftLogHandler(label: label, category: "PostgresNIO")
            }
            AppLogger.shared.info("DriverPostgres", "Connecting to \(connectHost):\(connectPort) db=\(profile.databaseName ?? "<default>") ssl=\(profile.effectiveSSLMode.rawValue)")
            let conn = try await PostgresConnection.connect(
                configuration: config,
                id: Int.random(in: 1...Int.max),
                logger: logger
            )
            openedConnection = conn
            if profile.isReadOnly {
                try await Self.executeSetupQuery(
                    "SET default_transaction_read_only = ON;",
                    on: conn,
                    logger: logger
                )
            }
            if let timeoutSec = profile.queryTimeoutSeconds, timeoutSec > 0 {
                try await Self.executeSetupQuery(
                    "SET statement_timeout = \(timeoutSec * 1000);",
                    on: conn,
                    logger: logger
                )
            }
            AppLogger.shared.info("DriverPostgres", "Connected to \(profile.name)")
            let driverConn = PostgresDriverConnection(
                profile: profile,
                connection: conn,
                tunnel: tunnel,
                logger: logger
            )
            return driverConn
        } catch {
            if let openedConnection {
                try? await openedConnection.close()
            }
            let diagnostic = Self.connectionFailureDescription(for: error)
            AppLogger.shared.error("DriverPostgres", "Connection failed: \(diagnostic)")
            if let tunnel {
                await tunnel.close()
            }
            throw DatabaseError.connectionFailed(diagnostic)
        }
    }

    private static func connectionFailureDescription(for error: Error) -> String {
        guard let postgresError = error as? PSQLError else {
            return error.localizedDescription
        }

        if let serverInfo = postgresError.serverInfo {
            let sqlState = serverInfo[.sqlState]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = serverInfo[.message]?.trimmingCharacters(in: .whitespacesAndNewlines)
            var lines: [String] = []

            if let sqlState, !sqlState.isEmpty {
                if let explanation = sqlStateExplanation(sqlState) {
                    lines.append("\(explanation) (SQLSTATE \(sqlState))")
                } else {
                    lines.append("SQLSTATE \(sqlState)")
                }
            }
            if let message, !message.isEmpty {
                lines.append(message)
            }
            if let detail = serverInfo[.detail]?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                lines.append("Detail: \(detail)")
            }
            if let hint = serverInfo[.hint]?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                lines.append("Hint: \(hint)")
            }

            if !lines.isEmpty {
                return lines.joined(separator: "\n")
            }
        }

        let underlyingMessage = postgresError.underlying?.localizedDescription
        switch postgresError.code {
        case .sslUnsupported:
            return "The PostgreSQL server does not support SSL. Set SSL mode to Disable or enable SSL on the server."
        case .failedToAddSSLHandler:
            return "Could not initialize TLS/SSL. Check the SSL mode, CA certificate and client certificate.\(underlyingMessage.map { " Details: \($0)" } ?? "")"
        case .receivedUnencryptedDataAfterSSLRequest:
            return "The server returned unencrypted data during SSL negotiation. Check the configured SSL mode and server endpoint."
        case .authMechanismRequiresPassword:
            return "The server requires password authentication, but no password was supplied."
        case .unsupportedAuthMechanism:
            return "The server requested an authentication mechanism that this PostgreSQL driver does not support."
        case .saslError:
            return "SCRAM/SASL authentication failed. Check the username, password and server authentication settings.\(underlyingMessage.map { " Details: \($0)" } ?? "")"
        case .connectionError:
            return "Could not establish the PostgreSQL network connection. Check the host, port, firewall and network route.\(underlyingMessage.map { " Details: \($0)" } ?? "")"
        case .serverClosedConnection:
            return "The PostgreSQL server closed the connection before startup completed. Check the server logs, SSL requirements and connection access rules.\(underlyingMessage.map { " Details: \($0)" } ?? "")"
        default:
            if let underlyingMessage, !underlyingMessage.isEmpty {
                return "PostgreSQL connection failed (\(postgresError.code)): \(underlyingMessage)"
            }
            return "PostgreSQL connection failed (\(postgresError.code)). The server did not provide additional details."
        }
    }

    private static func sqlStateExplanation(_ code: String) -> String? {
        switch code {
        case "28P01":
            return "PostgreSQL rejected password/role authentication. Check the username, password, role and authentication method."
        case "28000":
            return "PostgreSQL rejected authorization. Check pg_hba.conf, the network allowlist and the role."
        case "3D000":
            return "The requested PostgreSQL database does not exist. Check the database name."
        case "08001":
            return "A PostgreSQL connection could not be established. Check the host, port and network route."
        case "08004":
            return "The PostgreSQL server rejected the connection. Check server access rules and connection limits."
        case "53300":
            return "The PostgreSQL server has reached its connection limit."
        default:
            return nil
        }
    }

    private static func executeSetupQuery(
        _ sql: String,
        on connection: PostgresConnection,
        logger: Logger
    ) async throws {
        let rows = try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
        for try await _ in rows {}
    }
}

public actor PostgresDriverConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = PostgresDialect()

    private var connection: PostgresConnection?
    private var tunnel: SSHTunnel?
    private let logger: Logger
    private var activeQueryTask: Task<QueryResult, Error>?
    private var columnCache: [String: (columns: [ColumnMetadata], cachedAt: Date)] = [:]
    private var rowCountCache: [String: (count: Int64, cachedAt: Date)] = [:]
    private let rowCountCacheTTL: TimeInterval = 3

    init(
        profile: ConnectionProfile,
        connection: PostgresConnection,
        tunnel: SSHTunnel?,
        logger: Logger
    ) {
        self.profile = profile
        self.connection = connection
        self.tunnel = tunnel
        self.logger = logger
    }

    public func testConnection() async throws {
        _ = try await executeInternal(sql: "SELECT 1;")
    }

    public func listDatabases() async throws -> [String] {
        let sql = "SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY datname;"
        let res = try await executeInternal(sql: sql)
        return res.rows.compactMap { row in
            guard let first = row.first, case .text(let name) = first else { return nil }
            return name
        }
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let objectsSQL = """
        SELECT table_schema, table_name, table_type
        FROM information_schema.tables
        WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
        ORDER BY CASE WHEN table_schema = 'public' THEN 0 ELSE 1 END, table_schema, table_type, table_name;
        """
        let tableRes = try await executeInternal(sql: objectsSQL)
        var results: [DatabaseObjectSummary] = tableRes.rows.compactMap { row in
            guard row.count >= 3,
                  case .text(let schema) = row[0],
                  case .text(let name) = row[1],
                  case .text(let typeStr) = row[2] else { return nil }
            let kind: TableObjectKind = typeStr.uppercased().contains("VIEW") ? .view : .table
            let displayName = (schema == "public") ? name : "\(schema).\(name)"
            return DatabaseObjectSummary(schema: schema, name: displayName, kind: kind)
        }

        let indexesSQL = """
        SELECT schemaname, indexname
        FROM pg_indexes
        WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
        ORDER BY schemaname, indexname;
        """
        if let indexRes = try? await executeInternal(sql: indexesSQL) {
            for row in indexRes.rows {
                guard row.count >= 2,
                      case .text(let schema) = row[0],
                      case .text(let name) = row[1] else { continue }
                let displayName = (schema == "public") ? name : "\(schema).\(name)"
                results.append(DatabaseObjectSummary(schema: schema, name: displayName, kind: .index))
            }
        }

        let triggersSQL = """
        SELECT n.nspname, t.tgname, c.relname, t.tgenabled
        FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE NOT t.tgisinternal
          AND n.nspname NOT IN ('pg_catalog', 'information_schema')
        ORDER BY n.nspname, t.tgname;
        """
        if let trigRes = try? await executeInternal(sql: triggersSQL) {
            for row in trigRes.rows where row.count >= 4 {
                guard let schema = row[0].nonEmptyString,
                      let tgName = row[1].nonEmptyString,
                      let tblName = row[2].nonEmptyString else { continue }
                let enabledState = row[3].displayText == "D" ? "DISABLED" : "ENABLED"
                let displayName = (schema == "public") ? tgName : "\(schema).\(tgName)"
                results.append(DatabaseObjectSummary(schema: schema, name: displayName, kind: .trigger, detail: "\(tblName) (\(enabledState))"))
            }
        }

        let routinesSQL = """
        SELECT n.nspname, p.proname, p.prokind::text
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
          AND p.prokind IN ('f', 'p')
        ORDER BY n.nspname, p.proname
        LIMIT 300;
        """
        if let routRes = try? await executeInternal(sql: routinesSQL) {
            for row in routRes.rows where row.count >= 3 {
                guard let schema = row[0].nonEmptyString,
                      let name = row[1].nonEmptyString else { continue }
                let isProc = row[2].displayText == "p"
                let displayName = (schema == "public") ? name : "\(schema).\(name)"
                results.append(DatabaseObjectSummary(schema: schema, name: displayName, kind: isProc ? .procedure : .function))
            }
        }

        let seqSQL = """
        SELECT n.nspname, c.relname
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE c.relkind = 'S'
          AND n.nspname NOT IN ('pg_catalog', 'information_schema')
        ORDER BY n.nspname, c.relname;
        """
        if let seqRes = try? await executeInternal(sql: seqSQL) {
            for row in seqRes.rows where row.count >= 2 {
                guard let schema = row[0].nonEmptyString, let name = row[1].nonEmptyString else { continue }
                let displayName = (schema == "public") ? name : "\(schema).\(name)"
                results.append(DatabaseObjectSummary(schema: schema, name: displayName, kind: .sequence))
            }
        }

        let enumSQL = """
        SELECT n.nspname, t.typname
        FROM pg_type t
        JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE t.typtype = 'e'
          AND n.nspname NOT IN ('pg_catalog', 'information_schema')
        ORDER BY n.nspname, t.typname;
        """
        if let enumRes = try? await executeInternal(sql: enumSQL) {
            for row in enumRes.rows where row.count >= 2 {
                guard let schema = row[0].nonEmptyString, let name = row[1].nonEmptyString else { continue }
                let displayName = (schema == "public") ? name : "\(schema).\(name)"
                results.append(DatabaseObjectSummary(schema: schema, name: displayName, kind: .enumType))
            }
        }
        return results
    }

    public func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String {
        let (schema, rawName) = splitSchemaAndName(object.name, fallbackSchema: object.schema ?? "public")
        switch object.kind {
        case .table, .view:
            let st = try await describeTable(database: database, table: object.name)
            return st.ddl ?? ""
        case .index:
            let sql = """
            SELECT indexdef FROM pg_indexes
            WHERE schemaname = \(dialect.formatLiteral(.text(schema)))
              AND indexname = \(dialect.formatLiteral(.text(rawName)))
            LIMIT 1;
            """
            let res = try await executeInternal(sql: sql)
            return res.rows.first?.first?.nonEmptyString ?? "-- INDEX \(object.name)"
        case .trigger:
            let sql = """
            SELECT pg_get_triggerdef(t.oid, true)
            FROM pg_trigger t
            JOIN pg_class c ON c.oid = t.tgrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(dialect.formatLiteral(.text(schema)))
              AND t.tgname = \(dialect.formatLiteral(.text(rawName)))
            LIMIT 1;
            """
            let res = try await executeInternal(sql: sql)
            return res.rows.first?.first?.nonEmptyString ?? "-- TRIGGER \(object.name)"
        case .function, .procedure:
            let sql = """
            SELECT pg_get_functiondef(p.oid)
            FROM pg_proc p
            JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = \(dialect.formatLiteral(.text(schema)))
              AND p.proname = \(dialect.formatLiteral(.text(rawName)))
            LIMIT 1;
            """
            let res = try await executeInternal(sql: sql)
            return res.rows.first?.first?.nonEmptyString ?? "-- \(object.kind.rawValue.uppercased()) \(object.name)"
        case .sequence:
            let sql = """
            SELECT 'CREATE SEQUENCE ' || quote_ident(schemaname) || '.' || quote_ident(sequencename)
                || ' START ' || start_value
                || ' INCREMENT BY ' || increment_by
                || ' MINVALUE ' || min_value
                || ' MAXVALUE ' || max_value
                || CASE WHEN cycle THEN ' CYCLE;' ELSE ' NO CYCLE;' END
            FROM pg_sequences
            WHERE schemaname = \(dialect.formatLiteral(.text(schema)))
              AND sequencename = \(dialect.formatLiteral(.text(rawName)))
            LIMIT 1;
            """
            let res = try await executeInternal(sql: sql)
            return res.rows.first?.first?.nonEmptyString ?? "-- SEQUENCE \(object.name)"
        case .enumType:
            let sql = """
            SELECT e.enumlabel
            FROM pg_type t
            JOIN pg_enum e ON e.enumtypid = t.oid
            JOIN pg_namespace n ON n.oid = t.typnamespace
            WHERE n.nspname = \(dialect.formatLiteral(.text(schema)))
              AND t.typname = \(dialect.formatLiteral(.text(rawName)))
            ORDER BY e.enumsortorder;
            """
            let res = try await executeInternal(sql: sql)
            let labels = res.rows.compactMap { $0.first?.nonEmptyString }.map { dialect.formatLiteral(.text($0)) }
            return "CREATE TYPE \(dialect.qualifiedTableName(table: rawName, schema: schema)) AS ENUM (\(labels.joined(separator: ", ")));"
        case .key:
            return "-- KEY \(object.name)"
        }
    }

    public func setTriggerEnabled(database: String?, triggerName: String, tableName: String?, enabled: Bool) async throws {
        if profile.isReadOnly { throw DatabaseError.readOnlyConnection }
        let (schema, rawTrig) = splitSchemaAndName(triggerName, fallbackSchema: "public")
        let resolvedTable: String
        if let tableName, !tableName.isEmpty {
            resolvedTable = tableName
        } else {
            let lookupSQL = """
            SELECT c.relname FROM pg_trigger t
            JOIN pg_class c ON c.oid = t.tgrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(dialect.formatLiteral(.text(schema))) AND t.tgname = \(dialect.formatLiteral(.text(rawTrig)))
            LIMIT 1;
            """
            let res = try await executeInternal(sql: lookupSQL)
            guard let found = res.rows.first?.first?.nonEmptyString else {
                throw DatabaseError.queryFailed("Could not locate parent table for trigger \(triggerName).")
            }
            resolvedTable = found
        }
        let action = enabled ? "ENABLE" : "DISABLE"
        let qualifiedTable = dialect.qualifiedTableName(table: resolvedTable, schema: schema)
        _ = try await executeInternal(sql: "ALTER TABLE \(qualifiedTable) \(action) TRIGGER \(dialect.quoteIdentifier(rawTrig));")
    }

    private func splitSchemaAndName(_ raw: String, fallbackSchema: String) -> (String, String) {
        let parts = raw.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            return (parts[0], parts[1])
        }
        return (fallbackSchema, raw)
    }

    public func fetchLockWaits() async throws -> [LockWaitItem] {
        let sql = """
        SELECT
            blocking.pid::text AS blocking_pid,
            COALESCE(blocking.usename, '') AS blocking_user,
            COALESCE(left(blocking.query, 180), '') AS blocking_query,
            blocked.pid::text AS blocked_pid,
            COALESCE(blocked.usename, '') AS blocked_user,
            COALESCE(left(blocked.query, 180), '') AS blocked_query,
            COALESCE(blocked.wait_event_type || ':' || blocked.wait_event, 'Lock') AS lock_detail
        FROM pg_stat_activity blocked
        JOIN pg_stat_activity blocking ON blocking.pid = ANY(pg_blocking_pids(blocked.pid))
        WHERE blocked.pid != blocking.pid
        LIMIT 50;
        """
        let res = (try? await executeInternal(sql: sql)) ?? QueryResult(columns: [], rows: [])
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
        let sql = """
        SELECT
            COUNT(*) FILTER (WHERE state = 'active')::int,
            COUNT(*) FILTER (WHERE wait_event IS NOT NULL AND state = 'active')::int,
            COUNT(*)::int
        FROM pg_stat_activity;
        """
        let act = try await executeInternal(sql: sql)
        let active = Int(act.rows.first?[0].int64Value ?? 0)
        let waiting = Int(act.rows.first?[1].int64Value ?? 0)
        let total = Int(act.rows.first?[2].int64Value ?? 0)

        let cacheSQL = """
        SELECT CASE WHEN SUM(blks_hit + blks_read) > 0
            THEN ROUND((SUM(blks_hit)::numeric / SUM(blks_hit + blks_read)) * 100, 2)::float8
            ELSE NULL END
        FROM pg_stat_database;
        """
        let cacheRes = try? await executeInternal(sql: cacheSQL)
        let hitRatio: Double? = {
            if let cell = cacheRes?.rows.first?.first {
                if case .real(let v) = cell { return v }
                if case .text(let s) = cell { return Double(s) }
            }
            return nil
        }()

        return ServerMetricsSample(
            activeSessions: active,
            waitingSessions: waiting,
            totalSessions: total,
            cacheHitRatio: hitRatio
        )
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let targetDB = database ?? profile.databaseName
        let sql = """
        SELECT
            n.nspname AS table_schema,
            c.relname AS table_name,
            CASE WHEN c.relkind IN ('v', 'm') THEN 'VIEW' ELSE 'TABLE' END AS table_type,
            COALESCE(am.amname, CASE WHEN c.relkind IN ('v', 'm') THEN 'view' ELSE 'table' END) AS engine,
            CASE
                WHEN c.relkind IN ('v', 'm') THEN NULL
                ELSE COALESCE(st.n_live_tup, CASE WHEN c.reltuples >= 0 THEN c.reltuples::bigint ELSE NULL END)
            END AS row_estimate,
            pg_relation_size(c.oid) AS data_bytes,
            pg_indexes_size(c.oid) AS index_bytes,
            pg_total_relation_size(c.oid) AS total_bytes,
            obj_description(c.oid, 'pg_class') AS table_comment,
            (
                SELECT COUNT(*)::bigint
                FROM pg_attribute a
                WHERE a.attrelid = c.oid
                  AND a.attnum > 0
                  AND NOT a.attisdropped
            ) AS column_count
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        LEFT JOIN pg_am am ON am.oid = c.relam
        LEFT JOIN pg_stat_user_tables st ON st.relid = c.oid
        WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
          AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
        ORDER BY CASE WHEN n.nspname = 'public' THEN 0 ELSE 1 END, n.nspname, c.relkind, c.relname;
        """
        let res = try await executeInternal(sql: sql)
        return res.rows.compactMap { row in
            guard row.count >= 10,
                  let schema = row[0].nonEmptyString,
                  let rawName = row[1].nonEmptyString else { return nil }
            let kind: TableObjectKind = row[2].displayText.uppercased().contains("VIEW") ? .view : .table
            let displayName = (schema == "public") ? rawName : "\(schema).\(rawName)"
            return TableMetadataSummary(
                database: targetDB ?? schema,
                schema: schema,
                name: displayName,
                kind: kind,
                engine: row[3].nonEmptyString,
                rowCountEstimate: row[4].int64Value,
                dataBytes: kind == .view ? nil : row[5].int64Value,
                indexBytes: kind == .view ? nil : row[6].int64Value,
                totalBytes: kind == .view ? nil : row[7].int64Value,
                comment: row[8].nonEmptyString,
                columnCount: row[9].int64Value.map(Int.init)
            )
        }
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        let sql = """
        SELECT table_schema, table_name, column_name, data_type, is_nullable, column_default
        FROM information_schema.columns
        WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
        ORDER BY table_schema, table_name, ordinal_position;
        """
        let res = try await executeInternal(sql: sql)
        var map: [String: [ColumnMetadata]] = [:]
        for row in res.rows {
            guard row.count >= 6 else { continue }
            let schema = row[0].displayText
            let rawTable = row[1].displayText
            let key = (schema == "public") ? rawTable : "\(schema).\(rawTable)"
            let col = ColumnMetadata(
                name: row[2].displayText,
                declaredType: row[3].isNull ? "" : row[3].displayText,
                isNullable: row[4].displayText.uppercased() == "YES",
                isPrimaryKey: false,
                defaultValue: row[5].isNull ? nil : row[5].displayText
            )
            map[key, default: []].append(col)
        }
        return map
    }

    public func listAllForeignKeys(database: String?) async throws -> [String: [ForeignKeyMetadata]] {
        let sql = """
        SELECT
            tc.table_schema,
            tc.table_name,
            kcu.column_name,
            ccu.table_name AS foreign_table_name,
            ccu.column_name AS foreign_column_name,
            rc.update_rule,
            rc.delete_rule
        FROM information_schema.table_constraints AS tc
        JOIN information_schema.key_column_usage AS kcu
          ON tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
        JOIN information_schema.constraint_column_usage AS ccu
          ON ccu.constraint_name = tc.constraint_name
         AND ccu.table_schema = tc.table_schema
        JOIN information_schema.referential_constraints AS rc
          ON rc.constraint_name = tc.constraint_name
         AND rc.constraint_schema = tc.table_schema
        WHERE tc.constraint_type = 'FOREIGN KEY'
          AND tc.table_schema NOT IN ('pg_catalog', 'information_schema')
        ORDER BY tc.table_schema, tc.table_name;
        """
        let res = try await executeInternal(sql: sql)
        var map: [String: [ForeignKeyMetadata]] = [:]
        for row in res.rows where row.count >= 7 {
            let schema = row[0].displayText
            let rawTable = row[1].displayText
            let key = (schema == "public") ? rawTable : "\(schema).\(rawTable)"
            let fk = ForeignKeyMetadata(
                fromColumn: row[2].displayText,
                toTable: row[3].displayText,
                toColumn: row[4].displayText,
                onUpdate: row[5].displayText,
                onDelete: row[6].displayText
            )
            map[key, default: []].append(fk)
        }
        return map
    }

    private func fetchColumnMetadata(schema: String, rawTable: String, forceRefresh: Bool = false) async throws -> [ColumnMetadata] {
        let cacheKey = "\(schema).\(rawTable)"
        if !forceRefresh,
           let cached = columnCache[cacheKey],
           Date().timeIntervalSince(cached.cachedAt) < 60 {
            return cached.columns
        }
        let schemaLiteral = dialect.formatLiteral(.text(schema))
        let tableLiteral = dialect.formatLiteral(.text(rawTable))
        let colSQL = """
        SELECT
            c.column_name,
            c.data_type,
            c.is_nullable,
            c.column_default,
            EXISTS (
                SELECT 1
                FROM information_schema.table_constraints tc
                JOIN information_schema.key_column_usage kcu
                  ON tc.constraint_name = kcu.constraint_name
                 AND tc.table_schema = kcu.table_schema
                WHERE tc.constraint_type = 'PRIMARY KEY'
                  AND tc.table_schema = c.table_schema
                  AND tc.table_name = c.table_name
                  AND kcu.column_name = c.column_name
            ) AS is_pk
        FROM information_schema.columns c
        WHERE c.table_schema = \(schemaLiteral)
          AND c.table_name = \(tableLiteral)
        ORDER BY c.ordinal_position;
        """
        let colRes = try await executeInternal(sql: colSQL)
        let cols: [ColumnMetadata] = colRes.rows.compactMap { row in
            guard row.count >= 5, case .text(let name) = row[0] else { return nil }
            let declaredType = row[1].isNull ? "" : row[1].displayText
            let isNullable = row[2].displayText.uppercased() == "YES"
            let defaultVal: String? = row[3].isNull ? nil : row[3].displayText
            let isPK: Bool = {
                if case .boolean(let b) = row[4] { return b }
                return false
            }()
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
        let (schema, rawTable) = splitSchemaAndTable(table)
        let schemaLiteral = dialect.formatLiteral(.text(schema))
        let tableLiteral = dialect.formatLiteral(.text(rawTable))
        let columns = try await fetchColumnMetadata(schema: schema, rawTable: rawTable, forceRefresh: true)

        let idxSQL = """
        SELECT indexname, indexdef
        FROM pg_indexes
        WHERE schemaname = \(schemaLiteral)
          AND tablename = \(tableLiteral)
        ORDER BY indexname;
        """
        let idxRes = (try? await executeInternal(sql: idxSQL)) ?? QueryResult(columns: [], rows: [])
        let indexes: [IndexMetadata] = idxRes.rows.compactMap { row in
            guard row.count >= 2, case .text(let name) = row[0] else { return nil }
            let def = row[1].isNull ? nil : row[1].displayText
            let isUnique = def?.uppercased().contains("CREATE UNIQUE INDEX") ?? false
            let cols = Self.extractIndexColumns(from: def)
            return IndexMetadata(name: name, isUnique: isUnique, columns: cols, ddl: def)
        }

        let fkSQL = """
        SELECT
            kcu.column_name,
            ccu.table_name AS foreign_table_name,
            ccu.column_name AS foreign_column_name,
            rc.update_rule,
            rc.delete_rule
        FROM information_schema.table_constraints AS tc
        JOIN information_schema.key_column_usage AS kcu
          ON tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
        JOIN information_schema.constraint_column_usage AS ccu
          ON ccu.constraint_name = tc.constraint_name
         AND ccu.table_schema = tc.table_schema
        JOIN information_schema.referential_constraints AS rc
          ON rc.constraint_name = tc.constraint_name
         AND rc.constraint_schema = tc.table_schema
        WHERE tc.constraint_type = 'FOREIGN KEY'
          AND tc.table_schema = \(schemaLiteral)
          AND tc.table_name = \(tableLiteral);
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

        let ddl = synthesizeCreateTableDDL(schema: schema, table: rawTable, columns: columns, foreignKeys: foreignKeys)
        return TableStructure(
            schema: schema,
            name: rawTable,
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
        let (schema, rawTable) = splitSchemaAndTable(table)
        let columns = try await fetchColumnMetadata(schema: schema, rawTable: rawTable)
        let pkCols = columns.filter(\.isPrimaryKey).map(\.name)

        let totalCount: Int64?
        let countSQL: String
        if filterSpec.isEmpty {
            // Use O(1) catalog row estimate for unfiltered browsing to avoid multi-second full scans.
            countSQL = """
            SELECT COALESCE(st.n_live_tup, CASE WHEN c.reltuples >= 0 THEN c.reltuples::bigint ELSE NULL END)
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_stat_user_tables st ON st.relid = c.oid
            WHERE n.nspname = \(dialect.formatLiteral(.text(schema)))
              AND c.relname = \(dialect.formatLiteral(.text(rawTable)));
            """
        } else {
            countSQL = dialect.buildCountQuery(table: rawTable, schema: schema, filterSpec: filterSpec)
        }
        if let cachedCount = cachedRowCount(for: countSQL) {
            totalCount = cachedCount
        } else if filterSpec.isEmpty {
            let countRes = try? await executeInternal(sql: countSQL)
            let count = countRes?.rows.first?.first?.int64Value
            totalCount = count
            cacheRowCount(count, for: countSQL)
        } else {
            let countRes = try await executeInternal(sql: countSQL)
            let count = countRes.rows.first?.first?.int64Value
            totalCount = count
            cacheRowCount(count, for: countSQL)
        }

        let selectSQL = dialect.buildSelectQuery(
            table: rawTable,
            schema: schema,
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

    private static func extractIndexColumns(from ddl: String?) -> [String] {
        guard let ddl,
              let rangeStart = ddl.range(of: "USING ") else { return [] }
        let afterUsing = ddl[rangeStart.upperBound...]
        guard let openParen = afterUsing.firstIndex(of: "("),
              let closeParen = afterUsing[afterUsing.index(after: openParen)...].lastIndex(of: ")") else {
            return []
        }
        let inner = afterUsing[afterUsing.index(after: openParen)..<closeParen]
        return inner.split(separator: ",").map { part in
            part.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .split(separator: " ").first.map(String.init) ?? ""
        }.filter { !$0.isEmpty }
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
            _ = try await executeInternal(sql: "BEGIN;")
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
        activeQueryTask?.cancel()
        activeQueryTask = nil
        if let connection {
            try? await connection.close()
            self.connection = nil
        }
        if let tunnel {
            await tunnel.close()
            self.tunnel = nil
        }
    }

    private func executeInternal(sql: String) async throws -> QueryResult {
        guard let connection else {
            throw DatabaseError.closed
        }

        let logger = self.logger
        let task = Task<QueryResult, Error> {
            let start = CFAbsoluteTimeGetCurrent()
            let sequence = try await connection.query(PostgresQuery(unsafeSQL: sql), logger: logger)
            var columns: [ColumnMetadata] = []
            var rows: [[CellValue]] = []

            for try await pgRow in sequence {
                try Task.checkCancellation()
                if columns.isEmpty {
                    columns = pgRow.map { cell in
                        ColumnMetadata(name: cell.columnName, declaredType: cell.dataType.description)
                    }
                }
                let decodedRow = pgRow.map { decodeCell($0) }
                rows.append(decodedRow)
            }

            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return QueryResult(
                columns: columns,
                rows: rows,
                affectedRows: 0,
                executionTimeMs: elapsedMs,
                executedSQL: sql
            )
        }

        activeQueryTask = task
        defer { activeQueryTask = nil }

        do {
            return try await task.value
        } catch is CancellationError {
            throw DatabaseError.cancelled
        } catch {
            let statement = sql.split(whereSeparator: \.isWhitespace).first.map(String.init)?.uppercased() ?? "UNKNOWN"
            AppLogger.shared.error(
                "DriverPostgres",
                "Query failed (statement=\(statement), sqlBytes=\(sql.utf8.count)): \(error.localizedDescription)"
            )
            throw DatabaseError.queryFailed(error.localizedDescription)
        }
    }

    private func decodeCell(_ cell: PostgresCell) -> CellValue {
        guard let bytes = cell.bytes else {
            return .null
        }
        switch cell.dataType {
        case .bool:
            if let val = try? cell.decode(Bool.self) {
                return .boolean(val)
            }
        case .int2, .int4, .int8, .oid:
            if let val = try? cell.decode(Int64.self) {
                return .integer(val)
            }
        case .float4, .float8:
            if let val = try? cell.decode(Double.self) {
                return .real(val)
            }
        case .bytea:
            if let data = try? cell.decode(Data.self) {
                return .blob(data)
            }
        case .uuid:
            if let uuid = try? cell.decode(UUID.self) {
                return .text(uuid.uuidString)
            }
        case .numeric:
            if let dec = try? cell.decode(Decimal.self) {
                return .text(NSDecimalNumber(decimal: dec).stringValue)
            }
        case .timestamp, .timestamptz, .date:
            if let date = try? cell.decode(Date.self) {
                return .text(ISO8601DateFormatter().string(from: date))
            }
        default:
            break
        }

        if let str = try? cell.decode(String.self) {
            return .text(str)
        }
        if let raw = bytes.getString(at: bytes.readerIndex, length: bytes.readableBytes) {
            return .text(raw)
        }
        return .blob(Data(bytes.readableBytesView))
    }

    private func splitSchemaAndTable(_ name: String) -> (String, String) {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            return (parts[0], parts[1])
        }
        return ("public", name)
    }

    private func synthesizeCreateTableDDL(
        schema: String,
        table: String,
        columns: [ColumnMetadata],
        foreignKeys: [ForeignKeyMetadata]
    ) -> String {
        let qualified = dialect.qualifiedTableName(table: table, schema: schema)
        var lines: [String] = columns.map { col in
            var line = "    \(dialect.quoteIdentifier(col.name)) \(col.declaredType)"
            if !col.isNullable { line += " NOT NULL" }
            if let def = col.defaultValue { line += " DEFAULT \(def)" }
            return line
        }
        let pkCols = columns.filter(\.isPrimaryKey).map { dialect.quoteIdentifier($0.name) }
        if !pkCols.isEmpty {
            lines.append("    PRIMARY KEY (\(pkCols.joined(separator: ", ")))")
        }
        for fk in foreignKeys {
            lines.append(
                "    FOREIGN KEY (\(dialect.quoteIdentifier(fk.fromColumn))) REFERENCES \(dialect.quoteIdentifier(fk.toTable))(\(dialect.quoteIdentifier(fk.toColumn))) ON UPDATE \(fk.onUpdate) ON DELETE \(fk.onDelete)"
            )
        }
        return "CREATE TABLE \(qualified) (\n\(lines.joined(separator: ",\n"))\n);"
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
