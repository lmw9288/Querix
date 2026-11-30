import Foundation

public struct KeyPair: Sendable, Hashable, Codable {
    public var column: String
    public var value: CellValue

    public init(column: String, value: CellValue) {
        self.column = column
        self.value = value
    }
}

public struct PendingInsert: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var values: [String: CellValue]

    public init(id: UUID = UUID(), values: [String: CellValue] = [:]) {
        self.id = id
        self.values = values
    }
}

public struct PendingUpdate: Sendable, Hashable {
    public var rowIndex: Int
    public var keyPairs: [KeyPair]
    public var changes: [String: CellValue]

    public init(rowIndex: Int, keyPairs: [KeyPair], changes: [String: CellValue]) {
        self.rowIndex = rowIndex
        self.keyPairs = keyPairs
        self.changes = changes
    }
}

public struct PendingDelete: Sendable, Hashable {
    public var rowIndex: Int
    public var keyPairs: [KeyPair]

    public init(rowIndex: Int, keyPairs: [KeyPair]) {
        self.rowIndex = rowIndex
        self.keyPairs = keyPairs
    }
}

public struct PendingChangeSet: Sendable, Hashable {
    public var table: String
    public var schema: String?
    public var updates: [Int: PendingUpdate] = [:]
    public var deletes: [Int: PendingDelete] = [:]
    public var inserts: [PendingInsert] = []

    public init(table: String, schema: String? = nil) {
        self.table = table
        self.schema = schema
    }

    public var isEmpty: Bool {
        updates.isEmpty && deletes.isEmpty && inserts.isEmpty
    }

    public var totalChangeCount: Int {
        updates.count + deletes.count + inserts.count
    }

    public mutating func setCellUpdate(
        rowIndex: Int,
        column: String,
        newValue: CellValue,
        originalValue: CellValue,
        keyPairs: [KeyPair]
    ) {
        if newValue == originalValue {
            updates[rowIndex]?.changes.removeValue(forKey: column)
            if updates[rowIndex]?.changes.isEmpty == true {
                updates.removeValue(forKey: rowIndex)
            }
            return
        }

        if var existing = updates[rowIndex] {
            existing.changes[column] = newValue
            updates[rowIndex] = existing
        } else {
            updates[rowIndex] = PendingUpdate(
                rowIndex: rowIndex,
                keyPairs: keyPairs,
                changes: [column: newValue]
            )
        }
    }

    public mutating func toggleDelete(rowIndex: Int, keyPairs: [KeyPair]) {
        if deletes[rowIndex] != nil {
            deletes.removeValue(forKey: rowIndex)
        } else {
            deletes[rowIndex] = PendingDelete(rowIndex: rowIndex, keyPairs: keyPairs)
        }
    }

    public mutating func addInsert(defaults: [String: CellValue] = [:]) -> UUID {
        let insert = PendingInsert(values: defaults)
        inserts.append(insert)
        return insert.id
    }

    public mutating func updateInsert(id: UUID, column: String, value: CellValue) {
        guard let idx = inserts.firstIndex(where: { $0.id == id }) else { return }
        inserts[idx].values[column] = value
    }

    public mutating func removeInsert(id: UUID) {
        inserts.removeAll { $0.id == id }
    }

    public mutating func clear() {
        updates.removeAll()
        deletes.removeAll()
        inserts.removeAll()
    }

    public func effectiveValue(rowIndex: Int, column: String, original: CellValue) -> CellValue {
        updates[rowIndex]?.changes[column] ?? original
    }

    public func isCellDirty(rowIndex: Int, column: String) -> Bool {
        updates[rowIndex]?.changes[column] != nil
    }

    public func isRowMarkedForDelete(_ rowIndex: Int) -> Bool {
        deletes[rowIndex] != nil
    }

    public func buildSQLStatements(dialect: any SQLDialect) throws -> [String] {
        let target = dialect.qualifiedTableName(table: table, schema: schema)
        var statements: [String] = []

        for rowIndex in updates.keys.sorted() {
            guard deletes[rowIndex] == nil, let update = updates[rowIndex], !update.changes.isEmpty else {
                continue
            }
            guard !update.keyPairs.isEmpty else {
                throw DatabaseError.queryFailed("Cannot update row without primary key.")
            }
            let setClauses = update.changes
                .sorted { $0.key < $1.key }
                .map { "\(dialect.quoteIdentifier($0.key)) = \(dialect.formatLiteral($0.value))" }
                .joined(separator: ", ")
            let whereClause = buildWhereClause(keyPairs: update.keyPairs, dialect: dialect)
            statements.append("UPDATE \(target) SET \(setClauses) WHERE \(whereClause);")
        }

        for rowIndex in deletes.keys.sorted() {
            guard let delete = deletes[rowIndex] else { continue }
            guard !delete.keyPairs.isEmpty else {
                throw DatabaseError.queryFailed("Cannot delete row without primary key.")
            }
            let whereClause = buildWhereClause(keyPairs: delete.keyPairs, dialect: dialect)
            statements.append("DELETE FROM \(target) WHERE \(whereClause);")
        }

        for insert in inserts {
            let sortedCols = insert.values.sorted { $0.key < $1.key }
            if sortedCols.isEmpty {
                statements.append("INSERT INTO \(target) DEFAULT VALUES;")
            } else {
                let colList = sortedCols.map { dialect.quoteIdentifier($0.key) }.joined(separator: ", ")
                let valList = sortedCols.map { dialect.formatLiteral($0.value) }.joined(separator: ", ")
                statements.append("INSERT INTO \(target) (\(colList)) VALUES (\(valList));")
            }
        }

        return statements
    }

    private func buildWhereClause(keyPairs: [KeyPair], dialect: any SQLDialect) -> String {
        keyPairs.map { pair in
            if pair.value.isNull {
                return "\(dialect.quoteIdentifier(pair.column)) IS NULL"
            }
            return "\(dialect.quoteIdentifier(pair.column)) = \(dialect.formatLiteral(pair.value))"
        }.joined(separator: " AND ")
    }
}
