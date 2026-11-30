import Foundation

public enum TableAlterOperation: Sendable, Hashable {
    case addColumn(name: String, type: String, isNullable: Bool, defaultValue: String?)
    case renameColumn(oldName: String, newName: String)
    case dropColumn(name: String)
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
            }
        }
    }
}
