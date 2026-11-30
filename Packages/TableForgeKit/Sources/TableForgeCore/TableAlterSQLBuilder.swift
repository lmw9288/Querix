import Foundation

public struct TableColumnDraft: Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var dataType: String
    public var isPrimaryKey: Bool
    public var isAutoIncrement: Bool
    public var isNullable: Bool
    public var defaultValue: String

    public init(
        id: UUID = UUID(),
        name: String,
        dataType: String = "TEXT",
        isPrimaryKey: Bool = false,
        isAutoIncrement: Bool = false,
        isNullable: Bool = true,
        defaultValue: String = ""
    ) {
        self.id = id
        self.name = name
        self.dataType = dataType
        self.isPrimaryKey = isPrimaryKey
        self.isAutoIncrement = isAutoIncrement
        self.isNullable = isNullable
        self.defaultValue = defaultValue
    }
}

public enum TableCreateSQLBuilder {
    public static func buildCreateTableSQL(
        table: String,
        schema: String? = nil,
        columns: [TableColumnDraft],
        dialect: any SQLDialect,
        kind: DatabaseKind,
        ifNotExists: Bool = true
    ) throws -> String {
        let trimmedTable = table.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTable.isEmpty else {
            throw DatabaseError.invalidConfiguration("Table name cannot be empty.")
        }
        let validCols = columns.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !validCols.isEmpty else {
            throw DatabaseError.invalidConfiguration("At least one column is required.")
        }

        let pkCols = validCols.filter(\.isPrimaryKey)
        let singlePK = pkCols.count == 1 ? pkCols[0] : nil

        var definitions: [String] = []
        for col in validCols {
            let name = dialect.quoteIdentifier(col.name.trimmingCharacters(in: .whitespacesAndNewlines))
            var rawType = col.dataType.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawType.isEmpty { rawType = "TEXT" }

            var parts: [String] = [name]
            if col.isAutoIncrement && col.isPrimaryKey {
                switch kind {
                case .sqlite:
                    parts.append("INTEGER PRIMARY KEY AUTOINCREMENT")
                case .mysql:
                    let typeToken = rawType.uppercased().contains("INT") ? rawType : "BIGINT"
                    parts.append("\(typeToken) NOT NULL AUTO_INCREMENT PRIMARY KEY")
                case .postgresql:
                    let typeToken = rawType.uppercased().contains("BIG") ? "BIGSERIAL" : "SERIAL"
                    parts.append("\(typeToken) PRIMARY KEY")
                case .duckdb, .clickhouse:
                    parts.append("\(rawType) PRIMARY KEY")
                case .redis, .mongodb:
                    parts.append(rawType)
                }
            } else {
                parts.append(rawType)
                if !col.isNullable || col.isPrimaryKey {
                    parts.append("NOT NULL")
                }
                let def = col.defaultValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !def.isEmpty {
                    parts.append("DEFAULT \(def)")
                }
                if singlePK?.id == col.id {
                    parts.append("PRIMARY KEY")
                }
            }
            definitions.append("    \(parts.joined(separator: " "))")
        }

        if pkCols.count > 1 {
            let pkList = pkCols.map { dialect.quoteIdentifier($0.name.trimmingCharacters(in: .whitespacesAndNewlines)) }.joined(separator: ", ")
            definitions.append("    PRIMARY KEY (\(pkList))")
        }

        let qualified = dialect.qualifiedTableName(table: trimmedTable, schema: schema)
        let ine = ifNotExists ? "IF NOT EXISTS " : ""
        return "CREATE TABLE \(ine)\(qualified) (\n\(definitions.joined(separator: ",\n"))\n);"
    }
}

public enum TableAlterOperation: Sendable, Hashable {
    case addColumn(name: String, type: String, isNullable: Bool, defaultValue: String?)
    case renameColumn(oldName: String, newName: String)
    case dropColumn(name: String)
    case createIndex(name: String, columns: [String], isUnique: Bool)
    case dropIndex(name: String)
    case addForeignKey(constraintName: String?, column: String, refTable: String, refColumn: String, onUpdate: String, onDelete: String)
    case dropForeignKey(constraintName: String)
}

public enum TableAlterSQLBuilder {
    public static func buildSQL(
        table: String,
        schema: String? = nil,
        operations: [TableAlterOperation],
        dialect: any SQLDialect,
        kind: DatabaseKind
    ) throws -> [String] {
        let qualified = dialect.qualifiedTableName(table: table, schema: schema)
        return try operations.map { op in
            switch op {
            case .addColumn(let name, let type, let isNullable, let defaultValue):
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedType = type.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty, !trimmedType.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Column name and type cannot be empty.")
                }
                var clause = "ALTER TABLE \(qualified) ADD COLUMN \(dialect.quoteIdentifier(trimmedName)) \(trimmedType)"
                if let def = defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines), !def.isEmpty {
                    clause += " DEFAULT \(def)"
                }
                if !isNullable {
                    // SQLite requires a DEFAULT when adding a NOT NULL column via ALTER TABLE.
                    if kind == .sqlite && (defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                        throw DatabaseError.invalidConfiguration("SQLite requires a DEFAULT value when adding a NOT NULL column.")
                    }
                    clause += " NOT NULL"
                }
                return clause + ";"

            case .renameColumn(let oldName, let newName):
                let oldTrimmed = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
                let newTrimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !oldTrimmed.isEmpty, !newTrimmed.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Column names cannot be empty.")
                }
                return "ALTER TABLE \(qualified) RENAME COLUMN \(dialect.quoteIdentifier(oldTrimmed)) TO \(dialect.quoteIdentifier(newTrimmed));"

            case .dropColumn(let name):
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Column name cannot be empty.")
                }
                return "ALTER TABLE \(qualified) DROP COLUMN \(dialect.quoteIdentifier(trimmed));"

            case .createIndex(let name, let columns, let isUnique):
                let idxName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanCols = columns.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                guard !idxName.isEmpty, !cleanCols.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Index name and at least one column are required.")
                }
                let uniqueSQL = isUnique ? "UNIQUE " : ""
                let quotedCols = cleanCols.map { dialect.quoteIdentifier($0) }.joined(separator: ", ")
                return "CREATE \(uniqueSQL)INDEX \(dialect.quoteIdentifier(idxName)) ON \(qualified) (\(quotedCols));"

            case .dropIndex(let name):
                let idxName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !idxName.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Index name cannot be empty.")
                }
                switch kind {
                case .mysql:
                    return "DROP INDEX \(dialect.quoteIdentifier(idxName)) ON \(qualified);"
                case .sqlite, .postgresql, .duckdb, .clickhouse:
                    let qualifiedIdx = (schema != nil && !(schema?.isEmpty ?? true) && kind == .postgresql)
                        ? dialect.qualifiedTableName(table: idxName, schema: schema)
                        : dialect.quoteIdentifier(idxName)
                    return "DROP INDEX IF EXISTS \(qualifiedIdx);"
                case .redis, .mongodb:
                    throw DatabaseError.unsupportedFeature("Unsupported on \(kind.displayName).")
                }

            case .addForeignKey(let constraintName, let column, let refTable, let refColumn, let onUpdate, let onDelete):
                guard kind != .sqlite else {
                    throw DatabaseError.unsupportedFeature("SQLite does not support ALTER TABLE ADD FOREIGN KEY directly. Create a new table or use SQL Console.")
                }
                let col = column.trimmingCharacters(in: .whitespacesAndNewlines)
                let targetTable = refTable.trimmingCharacters(in: .whitespacesAndNewlines)
                let targetCol = refColumn.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !col.isEmpty, !targetTable.isEmpty, !targetCol.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Foreign key column, reference table, and reference column are required.")
                }
                let cname = (constraintName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                    ?? "fk_\(table)_\(col)"
                let qualifiedRef = dialect.qualifiedTableName(table: targetTable, schema: schema)
                var sql = "ALTER TABLE \(qualified) ADD CONSTRAINT \(dialect.quoteIdentifier(cname)) FOREIGN KEY (\(dialect.quoteIdentifier(col))) REFERENCES \(qualifiedRef) (\(dialect.quoteIdentifier(targetCol)))"
                if !onUpdate.isEmpty { sql += " ON UPDATE \(onUpdate)" }
                if !onDelete.isEmpty { sql += " ON DELETE \(onDelete)" }
                return sql + ";"

            case .dropForeignKey(let constraintName):
                guard kind != .sqlite else {
                    throw DatabaseError.unsupportedFeature("SQLite does not support ALTER TABLE DROP FOREIGN KEY directly.")
                }
                let cname = constraintName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cname.isEmpty else {
                    throw DatabaseError.invalidConfiguration("Constraint name cannot be empty.")
                }
                switch kind {
                case .mysql:
                    return "ALTER TABLE \(qualified) DROP FOREIGN KEY \(dialect.quoteIdentifier(cname));"
                case .postgresql, .duckdb, .clickhouse:
                    return "ALTER TABLE \(qualified) DROP CONSTRAINT \(dialect.quoteIdentifier(cname));"
                case .sqlite, .redis, .mongodb:
                    throw DatabaseError.unsupportedFeature("Unsupported on \(kind.displayName).")
                }
            }
        }
    }
}
