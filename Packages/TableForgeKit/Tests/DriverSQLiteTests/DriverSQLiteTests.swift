import Foundation
import Testing
@testable import DriverSQLite
@testable import TableForgeCore

@Suite("DriverSQLite Tests")
struct DriverSQLiteTests {
    private func makeTempDBPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_test_\(UUID().uuidString).sqlite")
            .path
    }

    @Test("Connects, introspects schema, queries, and applies transactional edits")
    func endToEndSQLite() async throws {
        let path = makeTempDBPath()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let driver = SQLiteDriver()
        let profile = ConnectionProfile(name: "Test SQLite", kind: .sqlite, filePath: path)
        let conn = try await driver.connect(profile: profile, password: nil)

        try await conn.testConnection()

        let setupStatements = [
            "CREATE TABLE departments (id INTEGER PRIMARY KEY, name TEXT NOT NULL);",
            """
            CREATE TABLE employees (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                salary REAL DEFAULT 0,
                dept_id INTEGER REFERENCES departments(id) ON DELETE SET NULL,
                avatar BLOB
            );
            """,
            "CREATE INDEX idx_employees_name ON employees(name);",
            "CREATE VIEW active_employees AS SELECT id, name FROM employees;",
            "INSERT INTO departments (id, name) VALUES (1, 'Engineering'), (2, 'Design');",
            "INSERT INTO employees (name, salary, dept_id, avatar) VALUES ('Alice', 120.5, 1, X'DEADBEEF'), ('Bob', 95.0, 2, NULL), ('Charlie', 110.0, 1, NULL);"
        ]
        _ = try await conn.executeBatch(statements: setupStatements, inTransaction: true)

        let objects = try await conn.listObjects(database: nil)
        let tableNames = objects.filter { $0.kind == .table }.map(\.name)
        #expect(tableNames.contains("departments"))
        #expect(tableNames.contains("employees"))
        #expect(objects.contains { $0.kind == .view && $0.name == "active_employees" })
        #expect(objects.contains { $0.kind == .index && $0.name == "idx_employees_name" })

        let metadata = try await conn.listTableMetadata(database: "main")
        let employeesMeta = metadata.first { $0.name == "employees" }
        let departmentsMeta = metadata.first { $0.name == "departments" }
        let viewMeta = metadata.first { $0.name == "active_employees" }
        #expect(employeesMeta?.kind == .table)
        #expect(employeesMeta?.engine == "SQLite")
        #expect(employeesMeta?.columnCount == 5)
        #expect(employeesMeta?.rowCountEstimate == 3)
        if let empIdxBytes = employeesMeta?.indexBytes {
            #expect(empIdxBytes > 0)
        }
        #expect(departmentsMeta?.columnCount == 2)
        #expect(departmentsMeta?.rowCountEstimate == 2)
        #expect(viewMeta?.kind == .view)
        #expect(viewMeta?.columnCount == 2)

        let batchFKs = try await conn.listAllForeignKeys(database: nil)
        #expect(batchFKs["employees"]?.first?.toTable == "departments")

        let structure = try await conn.describeTable(database: nil, table: "employees")
        #expect(structure.columns.count == 5)
        #expect(structure.columns.first(where: { $0.name == "id" })?.isPrimaryKey == true)
        #expect(structure.foreignKeys.count == 1)
        #expect(structure.foreignKeys[0].toTable == "departments")
        #expect(structure.indexes.contains { $0.name == "idx_employees_name" })
        #expect(structure.ddl?.contains("CREATE TABLE employees") == true)

        // Query with filter + sort + pagination
        let filtered = try await conn.fetchTableData(
            database: nil,
            table: "employees",
            page: PageRequest(offset: 0, limit: 10),
            sort: TableSortOrder(column: "salary", ascending: false),
            filter: TableFilter(column: "name", op: .contains, value: "li")
        )
        #expect(filtered.totalRowCount == 2) // Alice & Charlie
        #expect(filtered.rows.count == 2)
        #expect(filtered.rows[0][1] == .text("Alice"))
        #expect(filtered.isEditable)

        // Apply staged edits in transaction
        var changeSet = PendingChangeSet(table: "employees")
        changeSet.setCellUpdate(
            rowIndex: 0,
            column: "salary",
            newValue: .real(135.0),
            originalValue: .real(120.5),
            keyPairs: [KeyPair(column: "id", value: .integer(1))]
        )
        _ = changeSet.addInsert(defaults: ["name": .text("Diana"), "salary": .real(140.0), "dept_id": .integer(1)])
        let stmts = try changeSet.buildSQLStatements(dialect: conn.dialect)
        _ = try await conn.executeBatch(statements: stmts, inTransaction: true)

        let updated = try await conn.execute(sql: "SELECT name, salary FROM employees WHERE name IN ('Alice', 'Diana') ORDER BY name;")
        #expect(updated.rows.count == 2)
        #expect(updated.rows[0][1] == .real(135.0))
        #expect(updated.rows[1][0] == .text("Diana"))

        await conn.close()
    }

    @Test("Read-only connection rejects mutating queries")
    func readOnlyEnforcement() async throws {
        let path = makeTempDBPath()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let driver = SQLiteDriver()
        let rwConn = try await driver.connect(
            profile: ConnectionProfile(name: "RW", kind: .sqlite, filePath: path),
            password: nil
        )
        _ = try await rwConn.execute(sql: "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT);")
        await rwConn.close()

        let roConn = try await driver.connect(
            profile: ConnectionProfile(name: "RO", kind: .sqlite, isReadOnly: true, filePath: path),
            password: nil
        )
        let readResult = try await roConn.execute(sql: "SELECT * FROM items;")
        #expect(readResult.rows.isEmpty)

        await #expect(throws: DatabaseError.readOnlyConnection) {
            _ = try await roConn.execute(sql: "INSERT INTO items (label) VALUES ('blocked');")
        }
        await roConn.close()
    }
}
