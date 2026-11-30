import Foundation

public enum SchemaLinterEngine {
    public static func analyze(
        structures: [TableStructure],
        metadataByName: [String: TableMetadataSummary] = [:],
        dialect: any SQLDialect,
        kind: DatabaseKind = .sqlite,
        schema: String? = nil
    ) -> [SchemaLintFinding] {
        var findings: [SchemaLintFinding] = []

        for table in structures {
            let pks = table.columns.filter(\.isPrimaryKey)
            let rowEst = metadataByName[table.name]?.rowCountEstimate ?? 0
            let qualified = dialect.qualifiedTableName(table: table.name, schema: schema)

            // 1. Missing primary key
            if pks.isEmpty && !table.columns.isEmpty {
                let candidateID = table.columns.first(where: { $0.name.lowercased() == "id" })
                let fixSQL: String? = candidateID.map { col in
                    "ALTER TABLE \(qualified) ADD PRIMARY KEY (\(dialect.quoteIdentifier(col.name)));"
                }
                findings.append(SchemaLintFinding(
                    severity: rowEst > 1_000 ? .critical : .warning,
                    tableName: table.name,
                    ruleCode: "MISSING_PK",
                    title: "Missing Primary Key",
                    detail: "Table '\(table.name)' has no PRIMARY KEY. Replication, row-level edits, and reliable updates require a unique primary key.",
                    suggestedFixSQL: fixSQL
                ))
            }

            // 2. Nullable primary key check
            for pk in pks where pk.isNullable {
                findings.append(SchemaLintFinding(
                    severity: .warning,
                    tableName: table.name,
                    ruleCode: "NULLABLE_PK",
                    title: "Nullable Primary Key Column (\(pk.name))",
                    detail: "Primary key column '\(pk.name)' is marked nullable, which violates relational strictness."
                ))
            }

            // 3. Foreign key columns lacking an index prefix
            for fk in table.foreignKeys {
                let hasIndex = pks.first?.name == fk.fromColumn
                    || table.indexes.contains { $0.columns.first == fk.fromColumn }
                if !hasIndex {
                    let idxName = "idx_\(table.name)_\(fk.fromColumn)"
                    let fixSQL = "CREATE INDEX \(dialect.quoteIdentifier(idxName)) ON \(qualified) (\(dialect.quoteIdentifier(fk.fromColumn)));"
                    findings.append(SchemaLintFinding(
                        severity: .warning,
                        tableName: table.name,
                        ruleCode: "UNINDEXED_FK",
                        title: "Unindexed Foreign Key '\(fk.fromColumn)'",
                        detail: "Foreign key '\(fk.fromColumn)' -> '\(fk.toTable).\(fk.toColumn)' lacks a leading index, slowing JOINs and parent DELETE cascades.",
                        suggestedFixSQL: fixSQL
                    ))
                }
            }

            // 4. Redundant prefix indexes (e.g., index(a) when unique/non-unique index(a, b) already exists)
            for idx in table.indexes where !idx.columns.isEmpty {
                let coveredBy = table.indexes.first { other in
                    other.name != idx.name
                    && other.columns.count > idx.columns.count
                    && Array(other.columns.prefix(idx.columns.count)) == idx.columns
                    && (!idx.isUnique || other.isUnique)
                }
                if let covering = coveredBy {
                    findings.append(SchemaLintFinding(
                        severity: .info,
                        tableName: table.name,
                        ruleCode: "REDUNDANT_INDEX",
                        title: "Redundant Index '\(idx.name)'",
                        detail: "Index '\(idx.name)' (\(idx.columns.joined(separator: ", "))) is already left-prefix covered by '\(covering.name)' (\(covering.columns.joined(separator: ", "))).",
                        suggestedFixSQL: (try? TableAlterSQLBuilder.buildSQL(
                            table: table.name,
                            schema: schema,
                            operations: [.dropIndex(name: idx.name)],
                            dialect: dialect,
                            kind: kind
                        ).first)
                    ))
                }
            }

            // 5. Very wide table hint (> 40 columns)
            if table.columns.count > 40 {
                findings.append(SchemaLintFinding(
                    severity: .info,
                    tableName: table.name,
                    ruleCode: "WIDE_TABLE",
                    title: "Wide Table (\(table.columns.count) columns)",
                    detail: "Consider vertical partitioning or JSON/extension tables if many columns are sparse."
                ))
            }
        }

        return findings.sorted { lhs, rhs in
            let rank: (SchemaLintSeverity) -> Int = { s in
                switch s {
                case .critical: return 0
                case .warning: return 1
                case .info: return 2
                }
            }
            let r0 = rank(lhs.severity)
            let r1 = rank(rhs.severity)
            if r0 != r1 { return r0 < r1 }
            return lhs.tableName < rhs.tableName
        }
    }
}
