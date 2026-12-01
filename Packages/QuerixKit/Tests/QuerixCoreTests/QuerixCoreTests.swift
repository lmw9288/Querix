import Foundation
import Testing
@testable import QuerixCore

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

@Suite("QuerixCore Tests")
struct QuerixCoreTests {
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

        let tsv = ResultExporter.exportTSV(result: result, includeHeaders: false)
        #expect(tsv == "1\ta, \"b\"\n2\t")

        let tsvWithHeader = ResultExporter.exportTSV(result: result, includeHeaders: true)
        #expect(tsvWithHeader == "id\tnote\n1\ta, \"b\"\n2\t")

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
            .appendingPathComponent("querix_log_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("querix.log")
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

    @Test("Builds multi-filter WHERE, multi-sort SELECT, and computes numeric grid stats")
    func multiFilterSortAndStats() {
        let dialect = TestDialect()
        let spec = TableFilterSpec(
            conditions: [
                TableFilterCondition(column: "age", op: .greaterOrEqual, value: "18"),
                TableFilterCondition(column: "status", op: .equals, value: "active"),
                TableFilterCondition(column: "ignored", op: .equals, value: "x", isEnabled: false)
            ],
            combinator: .or,
            rawWhere: "WHERE deleted_at IS NULL"
        )
        let sql = dialect.buildSelectQuery(
            table: "users",
            schema: nil,
            filterSpec: spec,
            sorts: [TableSortOrder(column: "score", ascending: false), TableSortOrder(column: "id", ascending: true)],
            page: PageRequest(offset: 0, limit: 50)
        )
        #expect(sql.contains("(\"age\" >= 18 OR \"status\" = 'active')"))
        #expect(sql.contains("(deleted_at IS NULL)"))
        #expect(sql.contains("ORDER BY \"score\" DESC, \"id\" ASC"))

        let res = QueryResult(
            columns: [ColumnMetadata(name: "amount")],
            rows: [[.integer(10)], [.real(25.5)], [.null], [.text("4.5")]]
        )
        let stats = TableGridColumnStats.compute(result: res, columnName: "amount")
        #expect(stats?.rowCount == 4)
        #expect(stats?.nullCount == 1)
        #expect(stats?.numericCount == 3)
        #expect(stats?.sum == 40.0)
        #expect(stats?.minValue == 4.5)
        #expect(stats?.maxValue == 25.5)
    }

    @Test("Generates CREATE TABLE, index, and FK migration SQL and SchemaDiff")
    func createTableAlterIndexAndSchemaDiff() throws {
        let dialect = TestDialect()
        let createSQL = try TableCreateSQLBuilder.buildCreateTableSQL(
            table: "orders",
            columns: [
                TableColumnDraft(name: "id", dataType: "INTEGER", isPrimaryKey: true, isAutoIncrement: true, isNullable: false),
                TableColumnDraft(name: "user_id", dataType: "INTEGER", isNullable: false)
            ],
            dialect: dialect,
            kind: .postgresql
        )
        #expect(createSQL.contains("SERIAL PRIMARY KEY"))

        let fkSQL = try TableAlterSQLBuilder.buildSQL(
            table: "orders",
            operations: [.addForeignKey(constraintName: nil, column: "user_id", refTable: "users", refColumn: "id", onUpdate: "CASCADE", onDelete: "RESTRICT")],
            dialect: dialect,
            kind: .postgresql
        )
        #expect(fkSQL[0].contains("FOREIGN KEY (\"user_id\") REFERENCES \"users\" (\"id\")"))

        let src = [
            TableStructure(
                name: "users",
                columns: [
                    ColumnMetadata(name: "id", declaredType: "INTEGER", isPrimaryKey: true),
                    ColumnMetadata(name: "email", declaredType: "TEXT")
                ],
                indexes: [IndexMetadata(name: "idx_users_email", isUnique: true, columns: ["email"])]
            )
        ]
        let dst = [
            TableStructure(
                name: "users",
                columns: [ColumnMetadata(name: "id", declaredType: "INTEGER", isPrimaryKey: true)]
            )
        ]
        let diff = SchemaDiffEngine.compare(source: src, target: dst, targetDialect: dialect, targetKind: .sqlite)
        #expect(diff.items.count == 2)
        #expect(diff.migrationScript.contains("ADD COLUMN \"email\""))
        #expect(diff.migrationScript.contains("CREATE UNIQUE INDEX \"idx_users_email\""))
    }

    @Test("CSVJSONImporter parses quoted CSV and JSON arrays and generates INSERTs")
    func csvAndJsonImporter() throws {
        let csv = "id,name,active,note\n1,\"Alice, Jr.\",true,\"Line 1\nLine 2\"\n2,Bob,false,NULL\n"
        let parsed = try CSVJSONImporter.parseCSV(csv)
        #expect(parsed.columns == ["id", "name", "active", "note"])
        #expect(parsed.rows.count == 2)
        #expect(parsed.rows[0][0] == .integer(1))
        #expect(parsed.rows[0][1] == .text("Alice, Jr."))
        #expect(parsed.rows[1][3] == .null)

        let jsonData = Data("[{\"name\":\"Ana\",\"score\":98.5}]".utf8)
        let jsonParsed = try CSVJSONImporter.parseJSON(jsonData)
        #expect(jsonParsed.columns == ["name", "score"])
        #expect(jsonParsed.rows[0][1] == .real(98.5))

        let inserts = try CSVJSONImporter.buildInsertStatements(
            table: "users",
            targetColumns: parsed.columns,
            rows: parsed.rows,
            dialect: TestDialect(),
            batchSize: 10
        )
        #expect(inserts.count == 1)
        #expect(inserts[0].contains("INSERT INTO \"users\""))
    }

    @Test("ExplainPlanParser, ResultDiffEngine, SQLContextAnalyzer, and SSHConfigParser work cleanly")
    func explainResultDiffSQLContextAndSSH() throws {
        let pgJSON = """
        [{"Plan":{"Node Type":"Hash Join","Plan Rows":10,"Total Cost":42.5,"Actual Total Time":3.2,"Plans":[{"Node Type":"Seq Scan","Relation Name":"users","Alias":"u","Plan Rows":50,"Total Cost":12.0}]},"Execution Time":4.1}]
        """
        let pgPlan = ExplainPlanParser.parsePostgresJSON(pgJSON)
        #expect(pgPlan?.hasFullTableScan == true)
        #expect(pgPlan?.flattenedCount == 2)
        #expect(pgPlan?.executionTimeMs == 4.1)

        let base = QueryResult(
            columns: [ColumnMetadata(name: "id", isPrimaryKey: true), ColumnMetadata(name: "name")],
            rows: [[.integer(1), .text("Alice")], [.integer(2), .text("Bob")]],
            primaryKeyColumns: ["id"]
        )
        let next = QueryResult(
            columns: [ColumnMetadata(name: "id", isPrimaryKey: true), ColumnMetadata(name: "name")],
            rows: [[.integer(1), .text("Alice V2")], [.integer(3), .text("Cara")]],
            primaryKeyColumns: ["id"]
        )
        let rDiff = ResultDiffEngine.compare(baseline: base, target: next)
        #expect(rDiff.modifiedCount == 1)
        #expect(rDiff.removedCount == 1)
        #expect(rDiff.addedCount == 1)

        let sql = "SELECT u. FROM users u JOIN orders o ON o.user_id = u.id"
        let dotOffset = (sql as NSString).range(of: "u.").upperBound
        let suggestions = SQLContextAnalyzer.autocompleteSuggestions(
            sql: sql,
            utf16CursorOffset: dotOffset,
            partialWord: "",
            columnsByTable: [
                "users": [ColumnMetadata(name: "email"), ColumnMetadata(name: "id")],
                "orders": [ColumnMetadata(name: "total")]
            ],
            fallbackIdentifiers: ["users", "orders", "total"],
            keywords: ["SELECT", "FROM"]
        )
        #expect(suggestions == ["email", "id"])

        let tableRanked = SQLContextAnalyzer.rankedCandidates(
            sql: "SELECT * FROM o",
            utf16CursorOffset: 15,
            partialWord: "o",
            columnsByTable: ["orders": [ColumnMetadata(name: "order_no", declaredType: "TEXT")]],
            tableNames: ["orders", "users"],
            fallbackIdentifiers: ["orders", "users", "order_no"],
            keywords: ["SELECT", "FROM", "OR", "ON"]
        )
        #expect(tableRanked.first?.label == "orders")
        #expect(tableRanked.first?.kind == .table)

        let sshCfg = """
        Host test-bastion
            HostName 192.0.2.10
            User test-user
            Port 2222
            IdentityFile ~/.ssh/id_test_key
        """
        let hosts = SSHConfigParser.parse(sshCfg)
        #expect(hosts.count == 1)
        #expect(hosts[0].alias == "test-bastion")
        #expect(hosts[0].port == 2222)
        #expect(hosts[0].username == "test-user")
    }

    @Test("SQLParameterEngine, DataMaskingEngine, MockDataGenerator, ImpactSQL, and XLSX/JSONL/UPSERT export")
    func newEnginesWorkEndToEnd() throws {
        // 1. Parameter extraction & binding (preserving ::cast and strings)
        let rawParamSQL = "SELECT id::text, ':literal' FROM users WHERE org_id = :org_id AND start = {{start_date}} AND rank >= $1;"
        let params = SQLParameterEngine.extractParameters(from: rawParamSQL)
        #expect(params.map(\.rawToken) == [":org_id", "{{start_date}}", "$1"])
        let bound = SQLParameterEngine.bind(
            sql: rawParamSQL,
            values: [":org_id": "42", "{{start_date}}": "2026-01-01", "$1": "5"],
            dialect: TestDialect()
        )
        #expect(bound.contains("org_id = 42"))
        #expect(bound.contains("start = '2026-01-01'"))
        #expect(bound.contains("rank >= 5"))
        #expect(bound.contains("id::text"))
        #expect(bound.contains("':literal'"))

        // 2. Masking rules
        let sampleResult = QueryResult(
            columns: [
                ColumnMetadata(name: "id", isPrimaryKey: true),
                ColumnMetadata(name: "user_email"),
                ColumnMetadata(name: "api_secret")
            ],
            rows: [[.integer(7), .text("alice@example.com"), .text("topsecret")]],
            primaryKeyColumns: ["id"]
        )
        let masked = DataMaskingEngine.mask(result: sampleResult, rules: DataMaskingEngine.defaultRules)
        #expect(masked.rows[0][0] == .integer(7))
        #expect(masked.rows[0][1] == .text("a***@example.com"))
        #expect(masked.rows[0][2] == .text("••••••••"))

        // 3. Mock data generation
        let structMeta = TableStructure(
            name: "users",
            columns: [
                ColumnMetadata(name: "id", declaredType: "INTEGER", isPrimaryKey: true),
                ColumnMetadata(name: "email", declaredType: "TEXT"),
                ColumnMetadata(name: "is_active", declaredType: "BOOLEAN")
            ]
        )
        let mockSQL = MockDataGenerator.generateInsertStatements(
            table: "users",
            structure: structMeta,
            strategies: [:],
            count: 5,
            dialect: TestDialect(),
            batchSize: 3
        )
        #expect(mockSQL.count == 2)
        #expect(mockSQL[0].contains("INSERT INTO \"users\""))

        // 4. Impact count & single-table SELECT extraction
        let impact = SQLSafetyAnalyzer.buildImpactCountSQL(for: "DELETE FROM users WHERE status = 'inactive';")
        #expect(impact == "SELECT COUNT(*) AS estimated_affected_rows FROM users WHERE status = 'inactive';")
        #expect(SQLSafetyAnalyzer.extractSingleSelectTargetTable(from: "SELECT id, name FROM \"orders\" WHERE id > 0;") == "orders")
        #expect(SQLSafetyAnalyzer.extractSingleSelectTargetTable(from: "SELECT * FROM a JOIN b ON a.id = b.id;") == nil)

        // 5. OOXML .xlsx, .jsonl, UPDATE, UPSERT export
        let xlsx = ResultExporter.exportData(result: sampleResult, format: .xlsx, tableName: "users")
        #expect(xlsx.prefix(2) == Data([0x50, 0x4B])) // ZIP PK header
        let jsonl = ResultExporter.export(result: sampleResult, format: .jsonl)
        #expect(jsonl.contains("\"user_email\":\"alice@example.com\""))
        let upsertPG = ResultExporter.export(result: sampleResult, format: .sqlUpsert, tableName: "users", primaryKeys: ["id"], dialect: TestDialect(), kind: .postgresql)
        #expect(upsertPG.contains("ON CONFLICT (\"id\") DO UPDATE SET"))
        let upsertMySQL = ResultExporter.export(result: sampleResult, format: .sqlUpsert, tableName: "users", primaryKeys: ["id"], dialect: TestDialect(), kind: .mysql)
        #expect(upsertMySQL.contains("ON DUPLICATE KEY UPDATE"))

        // 6. URI parsing for redis, duckdb, clickhouse, mongodb
        let redisURI = ParsedConnectionURI.parse("rediss://user:pw@cache.local:6380/2")
        #expect(redisURI?.kind == .redis)
        #expect(redisURI?.useSSL == true)
        #expect(redisURI?.port == 6380)
        #expect(ParsedConnectionURI.parse("/tmp/events.parquet")?.kind == .duckdb)
        #expect(ParsedConnectionURI.parse("clickhouse://default@ch.local:8123/analytics")?.kind == .clickhouse)
        #expect(ParsedConnectionURI.parse("mongodb://root:pass@mongo.local:27017/app")?.kind == .mongodb)
    }

    @Test("RowUndoBackupEngine, SchemaLinterEngine, SmartLimit, LiveTemplates, and ProxyJump")
    func enterpriseCoreHelpers() throws {
        // 1. RowUndoBackupEngine
        let delTarget = RowUndoBackupEngine.parseTarget(from: "DELETE FROM orders WHERE status = 'void';")
        #expect(delTarget?.verb == "DELETE")
        #expect(delTarget?.tableName == "orders")
        let backupSQL = RowUndoBackupEngine.buildBackupSelectSQL(target: delTarget!, schema: nil, dialect: TestDialect(), maxRows: 500)
        #expect(backupSQL == "SELECT * FROM \"orders\" WHERE status = 'void' LIMIT 500;")
        let restoreSQL = RowUndoBackupEngine.buildRestoreSQL(
            target: delTarget!,
            schema: nil,
            result: QueryResult(
                columns: [ColumnMetadata(name: "id", isPrimaryKey: true), ColumnMetadata(name: "total")],
                rows: [[.integer(99), .real(12.5)]]
            ),
            primaryKeys: ["id"],
            dialect: TestDialect()
        )
        #expect(restoreSQL == "INSERT INTO \"orders\" (\"id\", \"total\") VALUES (99, 12.5);")

        // 2. SchemaLinterEngine
        let structures = [
            TableStructure(
                name: "audit_logs",
                columns: [ColumnMetadata(name: "msg", declaredType: "TEXT")]
            ),
            TableStructure(
                name: "order_items",
                columns: [
                    ColumnMetadata(name: "id", declaredType: "INT", isPrimaryKey: true),
                    ColumnMetadata(name: "order_id", declaredType: "INT")
                ],
                indexes: [
                    IndexMetadata(name: "idx_order_id", isUnique: false, columns: ["order_id"]),
                    IndexMetadata(name: "idx_order_id_created", isUnique: false, columns: ["order_id", "id"])
                ],
                foreignKeys: [
                    ForeignKeyMetadata(fromColumn: "order_id", toTable: "orders", toColumn: "id", onUpdate: "NO ACTION", onDelete: "CASCADE")
                ]
            )
        ]
        let findings = SchemaLinterEngine.analyze(structures: structures, dialect: TestDialect())
        #expect(findings.contains(where: { $0.ruleCode == "MISSING_PK" && $0.tableName == "audit_logs" }))
        #expect(findings.contains(where: { $0.ruleCode == "REDUNDANT_INDEX" && $0.tableName == "order_items" }))

        // 3. Smart Limit & Live Templates
        let limited = SQLSmartLimitAndTemplates.applyDefaultRowLimitIfNeeded(sql: "SELECT * FROM users;", defaultLimit: 1000, kind: .postgresql)
        #expect(limited.wasAutoLimited)
        #expect(limited.sql == "SELECT * FROM users LIMIT 1000;")
        let alreadyLimited = SQLSmartLimitAndTemplates.applyDefaultRowLimitIfNeeded(sql: "SELECT * FROM users LIMIT 10;", defaultLimit: 1000, kind: .postgresql)
        #expect(!alreadyLimited.wasAutoLimited)
        #expect(SQLSmartLimitAndTemplates.expandAbbreviation("sf")?.contains("SELECT *") == true)

        // 4. SSH ProxyJump parse
        let jumpCfg = """
        Host test-db
            HostName 198.51.100.10
            User test-user
            ProxyJump jump.example.test:22
        """
        let parsedHosts = SSHConfigParser.parse(jumpCfg)
        #expect(parsedHosts.first?.proxyJump == "jump.example.test:22")
    }

    @Test("DataDiffEngine, NotebookExporter, and FederatedQueryParser work cleanly")
    func dataDiffNotebookAndFederated() throws {
        let src = QueryResult(
            columns: [ColumnMetadata(name: "id", isPrimaryKey: true), ColumnMetadata(name: "status"), ColumnMetadata(name: "amount")],
            rows: [
                [.integer(1), .text("paid"), .integer(100)],
                [.integer(2), .text("pending"), .integer(200)]
            ]
        )
        let tgt = QueryResult(
            columns: [ColumnMetadata(name: "id", isPrimaryKey: true), ColumnMetadata(name: "status"), ColumnMetadata(name: "amount")],
            rows: [
                [.integer(1), .text("pending"), .integer(100)],
                [.integer(3), .text("paid"), .integer(300)]
            ]
        )
        let diff = DataDiffEngine.compare(source: src, target: tgt, keyColumns: ["id"])
        #expect(diff.modifiedCount == 1)
        #expect(diff.missingInTargetCount == 1)
        #expect(diff.addedInTargetCount == 1)

        let syncSQL = DataDiffEngine.buildSyncSQL(diff: diff, targetTable: "orders", targetSchema: nil, dialect: TestDialect(), includeDeletes: true)
        #expect(syncSQL.contains("UPDATE"))
        #expect(syncSQL.contains("INSERT INTO"))
        #expect(syncSQL.contains("DELETE FROM"))

        let doc = SQLNotebookDocument(
            title: "Stuck Orders Investigation",
            cells: [
                SQLNotebookCell(kind: .markdown, title: "Context", content: "Checking stuck orders."),
                SQLNotebookCell(kind: .sql, title: "Count", content: "SELECT COUNT(*) FROM orders;")
            ]
        )
        let md = NotebookExporter.exportMarkdown(notebook: doc, resultsByCellID: [:])
        #expect(md.contains("# Stuck Orders Investigation"))
        let html = NotebookExporter.exportHTML(notebook: doc, resultsByCellID: [:])
        #expect(html.contains("<html"))

        let fed = FederatedQueryParser.rewrite(sql: "SELECT * FROM @prod_mysql.orders o JOIN @pg_users.accounts a ON a.id = o.user_id WHERE o.note != '@skip.me';")
        #expect(fed.isFederated)
        #expect(fed.references.count == 2)
        #expect(fed.references[0].connectionName == "prod_mysql")
        #expect(fed.references[1].tableName == "accounts")
        #expect(fed.rewrittenSQL.contains("_fed_0"))
        #expect(fed.rewrittenSQL.contains("'@skip.me'"))
    }
}
