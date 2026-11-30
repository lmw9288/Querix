import Foundation
import Testing
@testable import TableForgeCore

private struct TestDialect: SQLDialect {
    func quoteIdentifier(_ identifier: String) -> String {
        "\"\(identifier.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null: return "NULL"
        case .integer(let v): return String(v)
        case .real(let v): return String(v)
        case .boolean(let v): return v ? "1" : "0"
        case .text(let v): return "'\(v.replacingOccurrences(of: "'", with: "''"))'"
        case .blob(let d): return "X'\(d.map { String(format: "%02X", $0) }.joined())'"
        }
    }

    func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        "SELECT * FROM \(qualifiedTableName(table: table, schema: schema))"
    }

    func buildCountQuery(table: String, schema: String?, filter: TableFilter?) -> String {
        "SELECT COUNT(*) FROM \(qualifiedTableName(table: table, schema: schema))"
    }
}

@Suite("TableForgeCore Tests")
struct TableForgeCoreTests {
    @Test("Splits SQL statements while respecting quotes and comments")
    func sqlSplitter() {
        let sql = """
        -- comment with ; semicolon
        SELECT 'hello; world', 'it''s; fine';
        /* block ; comment
           spanning lines */
        INSERT INTO "my;table" (note) VALUES ('ok');
        SELECT 42
        """
        let statements = SQLStatementSplitter.split(sql)
        #expect(statements.count == 3)
        #expect(statements[0].contains("SELECT 'hello; world'"))
        #expect(statements[1].contains("INSERT INTO \"my;table\""))
        #expect(statements[2] == "SELECT 42")
    }

    @Test("Analyzes dangerous SQL statements accurately")
    func sqlSafety() {
        #expect(SQLSafetyAnalyzer.analyze("SELECT * FROM users") == .safe)
        #expect(SQLSafetyAnalyzer.analyze("PRAGMA table_info(users)") == .safe)
        #expect(SQLSafetyAnalyzer.analyze("DELETE FROM users WHERE id = 1") == .mutating(verb: "DELETE"))
        #expect(SQLSafetyAnalyzer.analyze("DELETE FROM users") == .dangerousWithoutWhere(verb: "DELETE"))
        // Should not be fooled by 'WHERE' inside a string literal
        #expect(SQLSafetyAnalyzer.analyze("UPDATE users SET bio = 'WHERE 1=1'") == .dangerousWithoutWhere(verb: "UPDATE"))
        #expect(SQLSafetyAnalyzer.analyze("DROP TABLE users") == .destructiveDDL(verb: "DROP"))
    }

    @Test("Tracks pending changes and reverts cleanly")
    func pendingChanges() throws {
        let dialect = TestDialect()
        var changes = PendingChangeSet(table: "users")

        changes.setCellUpdate(
            rowIndex: 0,
            column: "name",
            newValue: .text("Bob"),
            originalValue: .text("Alice"),
            keyPairs: [KeyPair(column: "id", value: .integer(1))]
        )
        #expect(changes.isCellDirty(rowIndex: 0, column: "name"))
        #expect(changes.totalChangeCount == 1)

        // Setting back to original clears dirty state
        changes.setCellUpdate(
            rowIndex: 0,
            column: "name",
            newValue: .text("Alice"),
            originalValue: .text("Alice"),
            keyPairs: [KeyPair(column: "id", value: .integer(1))]
        )
        #expect(!changes.isCellDirty(rowIndex: 0, column: "name"))
        #expect(changes.isEmpty)

        // Apply update, delete, insert
        changes.setCellUpdate(
            rowIndex: 1,
            column: "name",
            newValue: .text("O'Reilly"),
            originalValue: .text("Charlie"),
            keyPairs: [KeyPair(column: "id", value: .integer(2))]
        )
        changes.toggleDelete(rowIndex: 2, keyPairs: [KeyPair(column: "id", value: .integer(3))])
        _ = changes.addInsert(defaults: ["name": .text("NewUser")])

        let sqls = try changes.buildSQLStatements(dialect: dialect)
        #expect(sqls == [
            "UPDATE \"users\" SET \"name\" = 'O''Reilly' WHERE \"id\" = 2;",
            "DELETE FROM \"users\" WHERE \"id\" = 3;",
            "INSERT INTO \"users\" (\"name\") VALUES ('NewUser');"
        ])
    }

    @Test("Exports query results to CSV, JSON, and SQL INSERT")
    func exporter() {
        let result = QueryResult(
            columns: [
                ColumnMetadata(name: "id", declaredType: "INTEGER", isPrimaryKey: true),
                ColumnMetadata(name: "note", declaredType: "TEXT")
            ],
            rows: [
                [.integer(1), .text("a, \"b\"")],
                [.integer(2), .null]
            ],
            sourceTable: "items"
        )

        let csv = ResultExporter.export(result: result, format: .csv)
        #expect(csv == "id,note\n1,\"a, \"\"b\"\"\"\n2,")

        let sql = ResultExporter.export(result: result, format: .sqlInsert, dialect: TestDialect())
        #expect(sql.contains("INSERT INTO \"items\" (\"id\", \"note\") VALUES (1, 'a, \"b\"');"))
        #expect(sql.contains("INSERT INTO \"items\" (\"id\", \"note\") VALUES (2, NULL);"))

        let json = ResultExporter.export(result: result, format: .json)
        #expect(json.contains("\"id\" : 1"))
    }

    @Test("Builds ALTER TABLE statements and enforces SQLite NOT NULL DEFAULT rule")
    func alterTableSQLBuilder() throws {
        let dialect = TestDialect()
        let sqls = try TableAlterSQLBuilder.buildSQL(
            table: "users",
            operations: [
                .addColumn(name: "age", type: "INTEGER", isNullable: false, defaultValue: "0"),
                .renameColumn(oldName: "note", newName: "bio"),
                .dropColumn(name: "legacy")
            ],
            dialect: dialect,
            kind: .sqlite
        )
        #expect(sqls == [
            "ALTER TABLE \"users\" ADD COLUMN \"age\" INTEGER DEFAULT 0 NOT NULL;",
            "ALTER TABLE \"users\" RENAME COLUMN \"note\" TO \"bio\";",
            "ALTER TABLE \"users\" DROP COLUMN \"legacy\";"
        ])

        #expect(throws: DatabaseError.self) {
            _ = try TableAlterSQLBuilder.buildSQL(
                table: "users",
                operations: [.addColumn(name: "required_col", type: "TEXT", isNullable: false, defaultValue: nil)],
                dialect: dialect,
                kind: .sqlite
            )
        }
    }

    @Test("AppLogger writes, filters by level, and rotates log files")
    func appLoggerPersistenceAndRotation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_log_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("tableforge.log")
        let logger = AppLogger(logFileURL: logURL, maxFileBytes: 180, maxMemoryEntries: 50)

        logger.debug("Test", "debug message")
        logger.info("Test", "info message")
        logger.warning("Test", "warning message")
        logger.error("Test", "error message with enough text to exceed rotation threshold quickly")
        logger.info("Test", "post-rotation entry")

        let all = logger.recentEntries()
        #expect(all.count == 5)
        #expect(logger.recentEntries(minimumLevel: .warning).count == 2)

        let diskText = logger.readLogFileText()
        #expect(diskText.contains("post-rotation entry"))
        let backupURL = logURL.appendingPathExtension("1")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
    }

    @Test("SQLFormatter formats clauses and extracts statement at cursor")
    func sqlFormatterAndCursorExtraction() {
        let raw = "select id, name from users where id > 1 order by id desc limit 10;"
        let formatted = SQLFormatter.format(raw)
        #expect(formatted == "SELECT id, name\nFROM users\nWHERE id > 1\nORDER BY id DESC\nLIMIT 10;")

        let script = "SELECT 1;\nSELECT * FROM users WHERE name = 'a;b';\nSELECT 3;"
        let cursorInSecond = (script as NSString).range(of: "users").location
        let extracted = SQLFormatter.statementAtCursor(in: script, utf16Offset: cursorInSecond)
        #expect(extracted == "SELECT * FROM users WHERE name = 'a;b'")
    }

    @Test("ConnectionProfile decodes legacy single database and supports multi-database selection")
    func multiDatabaseProfileCoding() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Legacy MySQL",
          "kind": "mysql",
          "databaseName": "app_db"
        }
        """
        let decoded = try JSONDecoder().decode(ConnectionProfile.self, from: Data(legacyJSON.utf8))
        #expect(decoded.effectiveDatabases == ["app_db"])

        let multi = ConnectionProfile(
            name: "Multi MySQL",
            kind: .mysql,
            selectedDatabases: ["db1", "db2", "db1"]
        )
        #expect(multi.effectiveDatabases == ["db1", "db2"])
        #expect(multi.databaseName == "db1")
        #expect(multi.subtitle.contains("(2 DBs)"))
    }
}
