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

        let md = ResultExporter.export(result: result, format: .markdown)
        #expect(md.contains("| id | note |"))
        #expect(md.contains("| 2 | NULL |"))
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
        #expect(decoded.tags.isEmpty)
        #expect(decoded.groupName == nil)

        let multi = ConnectionProfile(
            name: "Multi MySQL",
            kind: .mysql,
            selectedDatabases: ["db1", "db2", "db1"],
            groupName: "  Core Work  ",
            tags: [" analytics ", "ReadOnly", "ANALYTICS", ""]
        )
        #expect(multi.effectiveDatabases == ["db1", "db2"])
        #expect(multi.databaseName == "db1")
        #expect(multi.subtitle.contains("(2 DBs)"))
        #expect(multi.groupName == "Core Work")
        #expect(multi.tags == ["analytics", "ReadOnly"])

        let encoded = try JSONEncoder().encode(multi)
        let roundTrip = try JSONDecoder().decode(ConnectionProfile.self, from: encoded)
        #expect(roundTrip.groupName == "Core Work")
        #expect(roundTrip.tags == ["analytics", "ReadOnly"])
    }

    @Test("CellDataTransformer auto-detects source formats and generates target conversions")
    func cellDataTransformerDetectionAndConversion() {
        // Unix timestamp (ms)
        let tsAnalysis = CellDataTransformer.analyze(.integer(1_700_000_000_000))
        #expect(tsAnalysis.primaryKind == .unixMilliseconds)
        #expect(tsAnalysis.detectedKinds.contains(.integer))
        #expect(tsAnalysis.targets.contains { $0.id == "ts.iso_utc" && $0.targetValue == .text("2023-11-14T22:13:20Z") })
        #expect(tsAnalysis.targets.contains { $0.id == "ts.sec" && $0.targetValue == .integer(1_700_000_000) })

        // ISO 8601 date string
        let isoAnalysis = CellDataTransformer.analyze(.text("2023-11-14T22:13:20Z"))
        #expect(isoAnalysis.primaryKind == .iso8601)
        #expect(isoAnalysis.targets.contains { $0.id == "dt.unix_s" && $0.targetValue == .integer(1_700_000_000) })

        // JSON object
        let jsonAnalysis = CellDataTransformer.analyze(.text("{\"b\":2,\"a\":1}"))
        #expect(jsonAnalysis.primaryKind == .jsonObject)
        #expect(jsonAnalysis.targets.contains { $0.id == "json.pretty" && $0.targetValue.displayText.contains("\n") })

        // Base64 encoded JSON
        let rawB64 = Data("{\"ok\":true}".utf8).base64EncodedString()
        let b64Analysis = CellDataTransformer.analyze(.text(rawB64))
        #expect(b64Analysis.detectedKinds.contains(.base64))
        #expect(b64Analysis.targets.contains { $0.id == "b64.utf8" && $0.targetValue == .text("{\"ok\":true}") })
        #expect(b64Analysis.targets.contains { $0.id == "b64.json" })

        // Hex string
        let hexAnalysis = CellDataTransformer.analyze(.text("0x48656c6c6f"))
        #expect(hexAnalysis.primaryKind == .hex)
        #expect(hexAnalysis.targets.contains { $0.id == "hex.utf8" && $0.targetValue == .text("Hello") })

        // UUID
        let uuidAnalysis = CellDataTransformer.analyze(.text("550e8400-e29b-41d4-a716-446655440000"))
        #expect(uuidAnalysis.primaryKind == .uuid)
        #expect(uuidAnalysis.targets.contains { $0.id == "uuid.compact" && $0.targetValue == .text("550e8400e29b41d4a716446655440000") })

        // JWT token (HS256 header + {"sub":"123"} + sig)
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjMifQ.signature"
        let jwtAnalysis = CellDataTransformer.analyze(.text(jwt))
        #expect(jwtAnalysis.primaryKind == .jwt)
        #expect(jwtAnalysis.targets.contains { $0.id == "jwt.payload" && $0.targetValue.displayText.contains("\"sub\" : \"123\"") })

        // NULL quick generators
        let nullAnalysis = CellDataTransformer.analyze(.null)
        #expect(nullAnalysis.primaryKind == .nullValue)
        #expect(nullAnalysis.targets.contains { $0.id == "gen.uuid" })
    }

    @Test("ParsedConnectionURI parses MySQL, PostgreSQL, and SQLite connection strings")
    func connectionURIParser() {
        let pg = ParsedConnectionURI.parse("postgresql://alice:s%40cret@db.example.com:5433/prod_db?sslmode=require")
        #expect(pg?.kind == .postgresql)
        #expect(pg?.host == "db.example.com")
        #expect(pg?.port == 5433)
        #expect(pg?.username == "alice")
        #expect(pg?.password == "s@cret")
        #expect(pg?.database == "prod_db")
        #expect(pg?.useSSL == true)

        let mysql = ParsedConnectionURI.parse("mysql://root@127.0.0.1/app")
        #expect(mysql?.kind == .mysql)
        #expect(mysql?.port == 3306)
        #expect(mysql?.database == "app")

        let sqlite = ParsedConnectionURI.parse("/tmp/local_test.sqlite")
        #expect(sqlite?.kind == .sqlite)
        #expect(sqlite?.filePath == "/tmp/local_test.sqlite")
    }
}
