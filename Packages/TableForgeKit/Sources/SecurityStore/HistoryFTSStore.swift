import Foundation
import SQLite3
import TableForgeCore

/// Embedded SQLite (+ FTS5) store for unlimited query history search and write-operation audit trail.
public final class HistorySQLiteStore: @unchecked Sendable {
    private let dbURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var fts5Available = false

    public init(databaseURL: URL) {
        self.dbURL = databaseURL
        openAndMigrate()
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func openAndMigrate() {
        lock.lock()
        defer { lock.unlock() }

        try? FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 3000)

        let schemaSQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS query_history (
            id TEXT PRIMARY KEY,
            connection_id TEXT NOT NULL,
            sql TEXT NOT NULL,
            executed_at REAL NOT NULL,
            duration_ms REAL NOT NULL,
            succeeded INTEGER NOT NULL,
            error_message TEXT,
            row_count INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_qh_executed_at ON query_history(executed_at DESC);
        CREATE INDEX IF NOT EXISTS idx_qh_conn_time ON query_history(connection_id, executed_at DESC);

        CREATE TABLE IF NOT EXISTS write_audit (
            id TEXT PRIMARY KEY,
            timestamp REAL NOT NULL,
            connection_id TEXT NOT NULL,
            connection_name TEXT NOT NULL,
            environment TEXT NOT NULL,
            database_name TEXT,
            sql TEXT NOT NULL,
            affected_rows INTEGER,
            succeeded INTEGER NOT NULL,
            error_message TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_wa_timestamp ON write_audit(timestamp DESC);
        """
        sqlite3_exec(handle, schemaSQL, nil, nil, nil)

        let ftsSQL = """
        CREATE VIRTUAL TABLE IF NOT EXISTS query_history_fts USING fts5(
            id UNINDEXED,
            sql,
            error_message
        );
        """
        if sqlite3_exec(handle, ftsSQL, nil, nil, nil) == SQLITE_OK {
            fts5Available = true
        }
    }

    public func insertHistory(_ item: QueryHistoryItem, maxEntries: Int = 50_000) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT OR REPLACE INTO query_history
            (id, connection_id, sql, executed_at, duration_ms, succeeded, error_message, row_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: item.id.uuidString)
            bindText(stmt, index: 2, value: item.connectionID.uuidString)
            bindText(stmt, index: 3, value: item.sql)
            sqlite3_bind_double(stmt, 4, item.executedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, item.durationMs)
            sqlite3_bind_int(stmt, 6, item.succeeded ? 1 : 0)
            if let err = item.errorMessage {
                bindText(stmt, index: 7, value: err)
            } else {
                sqlite3_bind_null(stmt, 7)
            }
            if let rows = item.rowCount {
                sqlite3_bind_int64(stmt, 8, Int64(rows))
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            sqlite3_step(stmt)
        }

        if fts5Available {
            let ftsInsert = "INSERT INTO query_history_fts (id, sql, error_message) VALUES (?, ?, ?);"
            var ftsStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, ftsInsert, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                defer { sqlite3_finalize(ftsStmt) }
                bindText(ftsStmt, index: 1, value: item.id.uuidString)
                bindText(ftsStmt, index: 2, value: item.sql)
                bindText(ftsStmt, index: 3, value: item.errorMessage ?? "")
                sqlite3_step(ftsStmt)
            }
        }

        if maxEntries > 0 {
            let trimSQL = """
            DELETE FROM query_history
            WHERE id NOT IN (
                SELECT id FROM query_history ORDER BY executed_at DESC LIMIT \(maxEntries)
            );
            """
            sqlite3_exec(db, trimSQL, nil, nil, nil)
        }
    }

    public func fetchHistory(
        searchQuery: String? = nil,
        connectionID: UUID? = nil,
        onlyFailed: Bool = false,
        minDurationMs: Double? = nil,
        limit: Int = 500
    ) -> [QueryHistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        var clauses: [String] = []
        enum Param { case text(String), double(Double) }
        var params: [Param] = []

        if let connectionID {
            clauses.append("q.connection_id = ?")
            params.append(.text(connectionID.uuidString))
        }
        if onlyFailed {
            clauses.append("q.succeeded = 0")
        }
        if let minDurationMs, minDurationMs > 0 {
            clauses.append("q.duration_ms >= ?")
            params.append(.double(minDurationMs))
        }

        let trimmedSearch = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var joinClause = ""
        if !trimmedSearch.isEmpty {
            if fts5Available, let ftsTerm = sanitizeFTSQuery(trimmedSearch) {
                joinClause = "JOIN query_history_fts f ON f.id = q.id"
                clauses.append("query_history_fts MATCH ?")
                params.append(.text(ftsTerm))
            } else {
                clauses.append("(LOWER(q.sql) LIKE ? OR LOWER(COALESCE(q.error_message, '')) LIKE ?)")
                let like = "%\(trimmedSearch.lowercased())%"
                params.append(.text(like))
                params.append(.text(like))
            }
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE \(clauses.joined(separator: " AND "))"
        let sql = """
        SELECT q.id, q.connection_id, q.sql, q.executed_at, q.duration_ms, q.succeeded, q.error_message, q.row_count
        FROM query_history q
        \(joinClause)
        \(whereSQL)
        ORDER BY q.executed_at DESC
        LIMIT \(max(1, limit));
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            // Fallback to LIKE if FTS syntax tripped on unusual punctuation.
            if !trimmedSearch.isEmpty && fts5Available {
                return fetchWithLikeFallback(db: db, search: trimmedSearch, connectionID: connectionID, onlyFailed: onlyFailed, minDurationMs: minDurationMs, limit: limit)
            }
            return []
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, param) in params.enumerated() {
            let bindIdx = Int32(idx + 1)
            switch param {
            case .text(let s): bindText(stmt, index: bindIdx, value: s)
            case .double(let d): sqlite3_bind_double(stmt, bindIdx, d)
            }
        }

        var items: [QueryHistoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeHistoryRow(stmt) {
                items.append(item)
            }
        }
        return items
    }

    public func historyCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM query_history;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        return 0
    }

    public func insertAuditEntry(_ entry: WriteAuditEntry, maxEntries: Int = 20_000) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT OR REPLACE INTO write_audit
            (id, timestamp, connection_id, connection_name, environment, database_name, sql, affected_rows, succeeded, error_message)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: entry.id.uuidString)
            sqlite3_bind_double(stmt, 2, entry.timestamp.timeIntervalSince1970)
            bindText(stmt, index: 3, value: entry.connectionID.uuidString)
            bindText(stmt, index: 4, value: entry.connectionName)
            bindText(stmt, index: 5, value: entry.environment.rawValue)
            if let dbName = entry.database {
                bindText(stmt, index: 6, value: dbName)
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            bindText(stmt, index: 7, value: entry.sql)
            if let aff = entry.affectedRows {
                sqlite3_bind_int64(stmt, 8, Int64(aff))
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            sqlite3_bind_int(stmt, 9, entry.succeeded ? 1 : 0)
            if let err = entry.errorMessage {
                bindText(stmt, index: 10, value: err)
            } else {
                sqlite3_bind_null(stmt, 10)
            }
            sqlite3_step(stmt)
        }

        if maxEntries > 0 {
            sqlite3_exec(db, "DELETE FROM write_audit WHERE id NOT IN (SELECT id FROM write_audit ORDER BY timestamp DESC LIMIT \(maxEntries));", nil, nil, nil)
        }
    }

    public func fetchAuditEntries(searchQuery: String? = nil, limit: Int = 500) -> [WriteAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sql: String
        if trimmed.isEmpty {
            sql = """
            SELECT id, timestamp, connection_id, connection_name, environment, database_name, sql, affected_rows, succeeded, error_message
            FROM write_audit
            ORDER BY timestamp DESC
            LIMIT \(max(1, limit));
            """
        } else {
            sql = """
            SELECT id, timestamp, connection_id, connection_name, environment, database_name, sql, affected_rows, succeeded, error_message
            FROM write_audit
            WHERE LOWER(sql) LIKE ? OR LOWER(connection_name) LIKE ? OR LOWER(COALESCE(database_name, '')) LIKE ?
            ORDER BY timestamp DESC
            LIMIT \(max(1, limit));
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        if !trimmed.isEmpty {
            let like = "%\(trimmed.lowercased())%"
            bindText(stmt, index: 1, value: like)
            bindText(stmt, index: 2, value: like)
            bindText(stmt, index: 3, value: like)
        }

        var list: [WriteAuditEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idStr = readText(stmt, col: 0), let id = UUID(uuidString: idStr),
                  let connStr = readText(stmt, col: 2), let connID = UUID(uuidString: connStr),
                  let connName = readText(stmt, col: 3),
                  let envStr = readText(stmt, col: 4),
                  let sqlText = readText(stmt, col: 6) else { continue }
            let ts = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            let env = ConnectionEnvironment(rawValue: envStr) ?? .development
            let dbName = readText(stmt, col: 5)
            let affected: Int? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 7))
            let succeeded = sqlite3_column_int(stmt, 8) != 0
            let err = readText(stmt, col: 9)
            list.append(WriteAuditEntry(
                id: id,
                timestamp: ts,
                connectionID: connID,
                connectionName: connName,
                environment: env,
                database: dbName,
                sql: sqlText,
                affectedRows: affected,
                succeeded: succeeded,
                errorMessage: err
            ))
        }
        return list
    }

    private func fetchWithLikeFallback(
        db: OpaquePointer,
        search: String,
        connectionID: UUID?,
        onlyFailed: Bool,
        minDurationMs: Double?,
        limit: Int
    ) -> [QueryHistoryItem] {
        var clauses = ["(LOWER(sql) LIKE ? OR LOWER(COALESCE(error_message, '')) LIKE ?)"]
        if connectionID != nil { clauses.append("connection_id = ?") }
        if onlyFailed { clauses.append("succeeded = 0") }
        if (minDurationMs ?? 0) > 0 { clauses.append("duration_ms >= ?") }
        let sql = """
        SELECT id, connection_id, sql, executed_at, duration_ms, succeeded, error_message, row_count
        FROM query_history
        WHERE \(clauses.joined(separator: " AND "))
        ORDER BY executed_at DESC
        LIMIT \(max(1, limit));
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        let like = "%\(search.lowercased())%"
        var idx: Int32 = 1
        bindText(stmt, index: idx, value: like); idx += 1
        bindText(stmt, index: idx, value: like); idx += 1
        if let connectionID {
            bindText(stmt, index: idx, value: connectionID.uuidString); idx += 1
        }
        if let minDurationMs, minDurationMs > 0 {
            sqlite3_bind_double(stmt, idx, minDurationMs); idx += 1
        }
        var items: [QueryHistoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeHistoryRow(stmt) { items.append(item) }
        }
        return items
    }

    private func decodeHistoryRow(_ stmt: OpaquePointer) -> QueryHistoryItem? {
        guard let idStr = readText(stmt, col: 0), let id = UUID(uuidString: idStr),
              let connStr = readText(stmt, col: 1), let connID = UUID(uuidString: connStr),
              let sqlText = readText(stmt, col: 2) else { return nil }
        let executedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
        let durationMs = sqlite3_column_double(stmt, 4)
        let succeeded = sqlite3_column_int(stmt, 5) != 0
        let err = readText(stmt, col: 6)
        let rowCount: Int? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 7))
        return QueryHistoryItem(
            id: id,
            connectionID: connID,
            sql: sqlText,
            executedAt: executedAt,
            durationMs: durationMs,
            succeeded: succeeded,
            errorMessage: err,
            rowCount: rowCount
        )
    }

    private func sanitizeFTSQuery(_ raw: String) -> String? {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\($0)*" }.joined(separator: " ")
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = value.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, transient)
        }
    }

    private func readText(_ stmt: OpaquePointer, col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }
}
