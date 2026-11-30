import Foundation

public struct TableSchemaDiffItem: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case missingTableInTarget
        case extraTableInTarget
        case missingColumnInTarget
        case columnTypeMismatch
        case missingIndexInTarget
        case missingForeignKeyInTarget
    }

    public let id: UUID
    public var tableName: String
    public var kind: Kind
    public var detail: String
    public var migrationSQL: String?

    public init(
        id: UUID = UUID(),
        tableName: String,
        kind: Kind,
        detail: String,
        migrationSQL: String? = nil
    ) {
        self.id = id
        self.tableName = tableName
        self.kind = kind
        self.detail = detail
        self.migrationSQL = migrationSQL
    }
}

public struct SchemaDiffReport: Sendable, Hashable {
    public var items: [TableSchemaDiffItem]
    public var migrationScript: String

    public var isIdentical: Bool { items.isEmpty }
}

public enum SchemaDiffEngine {
    public static func compare(
        source: [TableStructure],
        target: [TableStructure],
        targetSchema: String? = nil,
        targetDialect: any SQLDialect,
        targetKind: DatabaseKind
    ) -> SchemaDiffReport {
        let srcMap = Dictionary(uniqueKeysWithValues: source.map { ($0.name.lowercased(), $0) })
        let dstMap = Dictionary(uniqueKeysWithValues: target.map { ($0.name.lowercased(), $0) })

        var items: [TableSchemaDiffItem] = []

        for srcTable in source.sorted(by: { $0.name < $1.name }) {
            let key = srcTable.name.lowercased()
            guard let dstTable = dstMap[key] else {
                let drafts = srcTable.columns.map { col in
                    TableColumnDraft(
                        name: col.name,
                        dataType: col.declaredType.isEmpty ? "TEXT" : col.declaredType,
                        isPrimaryKey: col.isPrimaryKey,
                        isAutoIncrement: false,
                        isNullable: col.isNullable,
                        defaultValue: col.defaultValue ?? ""
                    )
                }
                let createSQL = try? TableCreateSQLBuilder.buildCreateTableSQL(
                    table: srcTable.name,
                    schema: targetSchema,
                    columns: drafts,
                    dialect: targetDialect,
                    kind: targetKind
                )
                items.append(
                    TableSchemaDiffItem(
                        tableName: srcTable.name,
                        kind: .missingTableInTarget,
                        detail: "Table '\(srcTable.name)' (\(srcTable.columns.count) columns) exists in source only.",
                        migrationSQL: createSQL
                    )
                )
                continue
            }

            let dstCols = Dictionary(uniqueKeysWithValues: dstTable.columns.map { ($0.name.lowercased(), $0) })
            for col in srcTable.columns {
                guard let matchCol = dstCols[col.name.lowercased()] else {
                    let sqls = try? TableAlterSQLBuilder.buildSQL(
                        table: srcTable.name,
                        schema: targetSchema,
                        operations: [.addColumn(
                            name: col.name,
                            type: col.declaredType.isEmpty ? "TEXT" : col.declaredType,
                            isNullable: true,
                            defaultValue: col.defaultValue
                        )],
                        dialect: targetDialect,
                        kind: targetKind
                    )
                    items.append(
                        TableSchemaDiffItem(
                            tableName: srcTable.name,
                            kind: .missingColumnInTarget,
                            detail: "Missing column '\(col.name)' (\(col.declaredType.isEmpty ? "ANY" : col.declaredType)).",
                            migrationSQL: sqls?.first
                        )
                    )
                    continue
                }

                let t1 = col.declaredType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let t2 = matchCol.declaredType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if t1 != t2 || col.isNullable != matchCol.isNullable {
                    items.append(
                        TableSchemaDiffItem(
                            tableName: srcTable.name,
                            kind: .columnTypeMismatch,
                            detail: "Column '\(col.name)': source (\(col.declaredType), nullable=\(col.isNullable)) vs target (\(matchCol.declaredType), nullable=\(matchCol.isNullable)).",
                            migrationSQL: nil
                        )
                    )
                }
            }

            let dstIdxKeys = Set(dstTable.indexes.map { $0.columns.map { $0.lowercased() }.joined(separator: ",") })
            for idx in srcTable.indexes where !idx.columns.isEmpty {
                let sig = idx.columns.map { $0.lowercased() }.joined(separator: ",")
                if !dstIdxKeys.contains(sig) {
                    let sqls = try? TableAlterSQLBuilder.buildSQL(
                        table: srcTable.name,
                        schema: targetSchema,
                        operations: [.createIndex(name: idx.name, columns: idx.columns, isUnique: idx.isUnique)],
                        dialect: targetDialect,
                        kind: targetKind
                    )
                    items.append(
                        TableSchemaDiffItem(
                            tableName: srcTable.name,
                            kind: .missingIndexInTarget,
                            detail: "Missing \(idx.isUnique ? "UNIQUE " : "")index '\(idx.name)' on (\(idx.columns.joined(separator: ", "))).",
                            migrationSQL: sqls?.first
                        )
                    )
                }
            }

            let dstFKSigs = Set(dstTable.foreignKeys.map { "\($0.fromColumn.lowercased())->\($0.toTable.lowercased()).\($0.toColumn.lowercased())" })
            for fk in srcTable.foreignKeys {
                let sig = "\(fk.fromColumn.lowercased())->\(fk.toTable.lowercased()).\(fk.toColumn.lowercased())"
                if !dstFKSigs.contains(sig) {
                    let sqls = try? TableAlterSQLBuilder.buildSQL(
                        table: srcTable.name,
                        schema: targetSchema,
                        operations: [.addForeignKey(
                            constraintName: nil,
                            column: fk.fromColumn,
                            refTable: fk.toTable,
                            refColumn: fk.toColumn,
                            onUpdate: fk.onUpdate,
                            onDelete: fk.onDelete
                        )],
                        dialect: targetDialect,
                        kind: targetKind
                    )
                    items.append(
                        TableSchemaDiffItem(
                            tableName: srcTable.name,
                            kind: .missingForeignKeyInTarget,
                            detail: "Missing FK '\(fk.fromColumn)' → \(fk.toTable).\(fk.toColumn).",
                            migrationSQL: sqls?.first
                        )
                    )
                }
            }
        }

        for dstTable in target.sorted(by: { $0.name < $1.name }) {
            if srcMap[dstTable.name.lowercased()] == nil {
                items.append(
                    TableSchemaDiffItem(
                        tableName: dstTable.name,
                        kind: .extraTableInTarget,
                        detail: "Table '\(dstTable.name)' exists in target only.",
                        migrationSQL: "-- DROP TABLE \(targetDialect.qualifiedTableName(table: dstTable.name, schema: targetSchema));"
                    )
                )
            }
        }

        let script = items.compactMap(\.migrationSQL).joined(separator: "\n\n")
        return SchemaDiffReport(items: items, migrationScript: script)
    }
}
