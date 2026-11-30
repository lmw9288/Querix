import Foundation

public struct LogicalDumpOptions: Sendable, Hashable {
    public var includeSchema: Bool
    public var includeData: Bool
    public var includeDropIfExists: Bool
    public var batchInsertSize: Int
    public var maxRowsPerTable: Int

    public init(
        includeSchema: Bool = true,
        includeData: Bool = true,
        includeDropIfExists: Bool = false,
        batchInsertSize: Int = 100,
        maxRowsPerTable: Int = 50_000
    ) {
        self.includeSchema = includeSchema
        self.includeData = includeData
        self.includeDropIfExists = includeDropIfExists
        self.batchInsertSize = batchInsertSize
        self.maxRowsPerTable = maxRowsPerTable
    }
}

public enum LogicalDumpEngine {
    /// Generates a portable `.sql` logical backup using the active DatabaseConnection.
    public static func dumpSQL(
        connection: any DatabaseConnection,
        database: String?,
        tables: [String],
        options: LogicalDumpOptions = LogicalDumpOptions(),
        progress: (@Sendable (String, Double) -> Void)? = nil
    ) async throws -> String {
        let dialect = connection.dialect
        let kind = connection.profile.kind
        let schema: String? = (kind == .mysql) ? database : nil

        var chunks: [String] = [
            "-- TableForge Logical SQL Dump",
            "-- Engine: \(kind.displayName) | Database: \(database ?? "<default>") | Generated: \(ISO8601DateFormatter().string(from: Date()))",
            ""
        ]

        let total = max(1, tables.count)
        for (idx, tableName) in tables.enumerated() {
            progress?(tableName, Double(idx) / Double(total))
            let structure = try await connection.describeTable(database: database, table: tableName)
            let qualified = dialect.qualifiedTableName(table: tableName, schema: schema)

            if options.includeDropIfExists {
                chunks.append("DROP TABLE IF EXISTS \(qualified);")
            }

            if options.includeSchema {
                if let ddl = structure.ddl?.trimmingCharacters(in: .whitespacesAndNewlines), !ddl.isEmpty {
                    chunks.append(ddl.hasSuffix(";") ? ddl : "\(ddl);")
                } else {
                    let drafts = structure.columns.map { col in
                        TableColumnDraft(
                            name: col.name,
                            dataType: col.declaredType.isEmpty ? "TEXT" : col.declaredType,
                            isPrimaryKey: col.isPrimaryKey,
                            isAutoIncrement: false,
                            isNullable: col.isNullable,
                            defaultValue: col.defaultValue ?? ""
                        )
                    }
                    chunks.append(try TableCreateSQLBuilder.buildCreateTableSQL(
                        table: tableName,
                        schema: schema,
                        columns: drafts,
                        dialect: dialect,
                        kind: kind,
                        ifNotExists: true
                    ))
                }
                chunks.append("")
            }

            if options.includeData {
                let pageSize = 500
                var exportedCount = 0

                while exportedCount < options.maxRowsPerTable {
                    let page = PageRequest(offset: exportedCount, limit: pageSize)
                    let result = try await connection.fetchTableData(
                        database: database,
                        table: tableName,
                        page: page,
                        sort: nil,
                        filter: nil
                    )
                    if result.rows.isEmpty { break }

                    let remaining = options.maxRowsPerTable - exportedCount
                    let rows = Array(result.rows.prefix(remaining))
                    let colNames = result.columns.map { dialect.quoteIdentifier($0.name) }.joined(separator: ", ")

                    var offset = 0
                    let batch = max(1, options.batchInsertSize)
                    while offset < rows.count {
                        let end = min(rows.count, offset + batch)
                        let tuples = rows[offset..<end].map { row in
                            "(" + row.map { dialect.formatLiteral($0) }.joined(separator: ", ") + ")"
                        }.joined(separator: ",\n  ")
                        chunks.append("INSERT INTO \(qualified) (\(colNames)) VALUES\n  \(tuples);")
                        offset = end
                    }

                    exportedCount += rows.count
                    if result.rows.count < pageSize { break }
                }
                chunks.append("")
            }
        }

        progress?("Done", 1.0)
        return chunks.joined(separator: "\n")
    }

    /// Generates target-dialect CREATE TABLE + INSERT statements to migrate tables from a source connection to a target connection.
    public static func buildMigrationStatements(
        sourceConnection: any DatabaseConnection,
        sourceDatabase: String?,
        targetDialect: any SQLDialect,
        targetKind: DatabaseKind,
        targetSchema: String?,
        tables: [String],
        includeDropTarget: Bool = false,
        maxRowsPerTable: Int = 50_000,
        progress: (@Sendable (String, Double) -> Void)? = nil
    ) async throws -> [String] {
        var statements: [String] = []
        let total = max(1, tables.count)

        for (idx, tableName) in tables.enumerated() {
            progress?(tableName, Double(idx) / Double(total))
            let structure = try await sourceConnection.describeTable(database: sourceDatabase, table: tableName)
            let qualifiedTarget = targetDialect.qualifiedTableName(table: tableName, schema: targetSchema)

            if includeDropTarget {
                statements.append("DROP TABLE IF EXISTS \(qualifiedTarget);")
            }

            let drafts = structure.columns.map { col in
                TableColumnDraft(
                    name: col.name,
                    dataType: mapType(col.declaredType, to: targetKind),
                    isPrimaryKey: col.isPrimaryKey,
                    isAutoIncrement: false,
                    isNullable: col.isNullable,
                    defaultValue: ""
                )
            }
            statements.append(try TableCreateSQLBuilder.buildCreateTableSQL(
                table: tableName,
                schema: targetSchema,
                columns: drafts,
                dialect: targetDialect,
                kind: targetKind,
                ifNotExists: true
            ))

            var copied = 0
            let pageSize = 500
            while copied < maxRowsPerTable {
                let page = PageRequest(offset: copied, limit: pageSize)
                let data = try await sourceConnection.fetchTableData(
                    database: sourceDatabase,
                    table: tableName,
                    page: page,
                    sort: nil,
                    filter: nil
                )
                if data.rows.isEmpty { break }
                let rows = Array(data.rows.prefix(maxRowsPerTable - copied))
                let colList = data.columns.map { targetDialect.quoteIdentifier($0.name) }.joined(separator: ", ")

                var offset = 0
                let batch = 100
                while offset < rows.count {
                    let end = min(rows.count, offset + batch)
                    let tuples = rows[offset..<end].map { row in
                        "(" + row.map { targetDialect.formatLiteral($0) }.joined(separator: ", ") + ")"
                    }.joined(separator: ",\n  ")
                    statements.append("INSERT INTO \(qualifiedTarget) (\(colList)) VALUES\n  \(tuples);")
                    offset = end
                }
                copied += rows.count
                if data.rows.count < pageSize { break }
            }
        }

        progress?("Done", 1.0)
        return statements
    }

    private static func mapType(_ raw: String, to kind: DatabaseKind) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.isEmpty { return "TEXT" }
        if upper.contains("BIGINT") || upper.contains("BIGSERIAL") {
            return kind == .sqlite ? "INTEGER" : "BIGINT"
        }
        if upper.contains("INT") || upper.contains("SERIAL") {
            return kind == .sqlite ? "INTEGER" : "INT"
        }
        if upper.contains("BOOL") {
            switch kind {
            case .mysql: return "TINYINT(1)"
            case .postgresql, .duckdb: return "BOOLEAN"
            case .clickhouse: return "Bool"
            case .sqlite, .redis, .mongodb: return "INTEGER"
            }
        }
        if upper.contains("JSON") {
            switch kind {
            case .postgresql: return "JSONB"
            case .mysql, .duckdb: return "JSON"
            case .sqlite, .redis, .clickhouse, .mongodb: return "TEXT"
            }
        }
        if upper.contains("TIMESTAMP") || upper.contains("DATETIME") {
            switch kind {
            case .postgresql, .duckdb: return "TIMESTAMP"
            case .mysql, .clickhouse: return "DateTime"
            case .sqlite, .redis, .mongodb: return "TEXT"
            }
        }
        if upper.contains("DOUBLE") || upper.contains("FLOAT") || upper.contains("REAL") {
            return (kind == .postgresql || kind == .duckdb) ? "DOUBLE PRECISION" : (kind == .mysql || kind == .clickhouse ? "DOUBLE" : "REAL")
        }
        if upper.contains("VARCHAR") {
            return kind == .sqlite ? "TEXT" : raw
        }
        if upper.contains("TEXT") || upper.contains("CHAR") {
            return kind == .mysql && upper == "TEXT" ? "TEXT" : (kind == .sqlite ? "TEXT" : raw)
        }
        return raw
    }
}
