import Foundation

public enum DataDiffRowStatus: String, Sendable, Hashable {
    case identical
    case modified
    case addedInTarget
    case missingInTarget
}

public struct DataDiffRow: Identifiable, Sendable {
    public let id: String
    public let keyDisplay: String
    public let status: DataDiffRowStatus
    public let sourceRow: [CellValue]?
    public let targetRow: [CellValue]?
    public let changedColumnIndices: Set<Int>

    public init(
        id: String,
        keyDisplay: String,
        status: DataDiffRowStatus,
        sourceRow: [CellValue]?,
        targetRow: [CellValue]?,
        changedColumnIndices: Set<Int> = []
    ) {
        self.id = id
        self.keyDisplay = keyDisplay
        self.status = status
        self.sourceRow = sourceRow
        self.targetRow = targetRow
        self.changedColumnIndices = changedColumnIndices
    }
}

public struct DataDiffSummary: Sendable {
    public let columns: [String]
    public let keyColumns: [String]
    public let rows: [DataDiffRow]
    public let identicalCount: Int
    public let modifiedCount: Int
    public let addedInTargetCount: Int
    public let missingInTargetCount: Int

    public init(
        columns: [String],
        keyColumns: [String],
        rows: [DataDiffRow],
        identicalCount: Int,
        modifiedCount: Int,
        addedInTargetCount: Int,
        missingInTargetCount: Int
    ) {
        self.columns = columns
        self.keyColumns = keyColumns
        self.rows = rows
        self.identicalCount = identicalCount
        self.modifiedCount = modifiedCount
        self.addedInTargetCount = addedInTargetCount
        self.missingInTargetCount = missingInTargetCount
    }
}

public enum DataDiffEngine {
    /// Compares source vs target datasets keyed by `keyColumns` and generates row/cell level deltas.
    public static func compare(
        source: QueryResult,
        target: QueryResult,
        keyColumns: [String]
    ) -> DataDiffSummary {
        let keys = keyColumns.isEmpty
            ? (source.columns.first.map { [$0.name] } ?? [])
            : keyColumns

        let srcColIdx = Dictionary(source.columns.enumerated().map { ($0.element.name.lowercased(), $0.offset) }, uniquingKeysWith: { a, _ in a })
        let tgtColIdx = Dictionary(target.columns.enumerated().map { ($0.element.name.lowercased(), $0.offset) }, uniquingKeysWith: { a, _ in a })

        var unifiedCols: [String] = source.columns.map(\.name)
        var seenCols = Set(unifiedCols.map { $0.lowercased() })
        for col in target.columns where !seenCols.contains(col.name.lowercased()) {
            unifiedCols.append(col.name)
            seenCols.insert(col.name.lowercased())
        }

        func makeKey(row: [CellValue], map: [String: Int]) -> String {
            keys.map { keyName -> String in
                if let idx = map[keyName.lowercased()], idx < row.count {
                    return row[idx].displayText
                }
                return "∅"
            }.joined(separator: " | ")
        }

        func project(row: [CellValue], map: [String: Int]) -> [CellValue] {
            unifiedCols.map { colName in
                if let idx = map[colName.lowercased()], idx < row.count {
                    return row[idx]
                }
                return .null
            }
        }

        var sourceByKey: [String: [CellValue]] = [:]
        var sourceKeyOrder: [String] = []
        for row in source.rows {
            let k = makeKey(row: row, map: srcColIdx)
            if sourceByKey[k] == nil {
                sourceKeyOrder.append(k)
            }
            sourceByKey[k] = project(row: row, map: srcColIdx)
        }

        var targetByKey: [String: [CellValue]] = [:]
        var targetKeyOrder: [String] = []
        for row in target.rows {
            let k = makeKey(row: row, map: tgtColIdx)
            if targetByKey[k] == nil {
                targetKeyOrder.append(k)
            }
            targetByKey[k] = project(row: row, map: tgtColIdx)
        }

        var diffRows: [DataDiffRow] = []
        var identical = 0
        var modified = 0
        var missingInTarget = 0
        var addedInTarget = 0

        for k in sourceKeyOrder {
            guard let sRow = sourceByKey[k] else { continue }
            if let tRow = targetByKey[k] {
                var changedCols = Set<Int>()
                for idx in unifiedCols.indices {
                    if sRow[idx] != tRow[idx] {
                        changedCols.insert(idx)
                    }
                }
                if changedCols.isEmpty {
                    identical += 1
                    diffRows.append(DataDiffRow(id: "eq:\(k)", keyDisplay: k, status: .identical, sourceRow: sRow, targetRow: tRow))
                } else {
                    modified += 1
                    diffRows.append(DataDiffRow(id: "mod:\(k)", keyDisplay: k, status: .modified, sourceRow: sRow, targetRow: tRow, changedColumnIndices: changedCols))
                }
            } else {
                missingInTarget += 1
                diffRows.append(DataDiffRow(id: "miss:\(k)", keyDisplay: k, status: .missingInTarget, sourceRow: sRow, targetRow: nil))
            }
        }

        for k in targetKeyOrder where sourceByKey[k] == nil {
            if let tRow = targetByKey[k] {
                addedInTarget += 1
                diffRows.append(DataDiffRow(id: "add:\(k)", keyDisplay: k, status: .addedInTarget, sourceRow: nil, targetRow: tRow))
            }
        }

        return DataDiffSummary(
            columns: unifiedCols,
            keyColumns: keys,
            rows: diffRows,
            identicalCount: identical,
            modifiedCount: modified,
            addedInTargetCount: addedInTarget,
            missingInTargetCount: missingInTarget
        )
    }

    /// Generates idempotent synchronization SQL to bring `targetTable` in line with `source`.
    public static func buildSyncSQL(
        diff: DataDiffSummary,
        targetTable: String,
        targetSchema: String?,
        dialect: any SQLDialect,
        includeDeletes: Bool = false
    ) -> String {
        let qualified = dialect.qualifiedTableName(table: targetTable, schema: targetSchema)
        let keySet = Set(diff.keyColumns.map { $0.lowercased() })
        var statements: [String] = []

        for row in diff.rows {
            switch row.status {
            case .identical:
                continue
            case .missingInTarget:
                guard let sRow = row.sourceRow else { continue }
                let colsSQL = diff.columns.map { dialect.quoteIdentifier($0) }.joined(separator: ", ")
                let valsSQL = sRow.map { dialect.formatLiteral($0) }.joined(separator: ", ")
                statements.append("INSERT INTO \(qualified) (\(colsSQL)) VALUES (\(valsSQL));")
            case .modified:
                guard let sRow = row.sourceRow, !diff.keyColumns.isEmpty else { continue }
                let setClauses = row.changedColumnIndices.sorted().compactMap { idx -> String? in
                    let colName = diff.columns[idx]
                    guard !keySet.contains(colName.lowercased()) else { return nil }
                    return "\(dialect.quoteIdentifier(colName)) = \(dialect.formatLiteral(sRow[idx]))"
                }
                guard !setClauses.isEmpty else { continue }
                let whereClauses = diff.keyColumns.compactMap { keyCol -> String? in
                    guard let idx = diff.columns.firstIndex(where: { $0.caseInsensitiveCompare(keyCol) == .orderedSame }) else {
                        return nil
                    }
                    let val = sRow[idx]
                    if case .null = val {
                        return "\(dialect.quoteIdentifier(keyCol)) IS NULL"
                    }
                    return "\(dialect.quoteIdentifier(keyCol)) = \(dialect.formatLiteral(val))"
                }
                guard !whereClauses.isEmpty else { continue }
                statements.append("UPDATE \(qualified) SET \(setClauses.joined(separator: ", ")) WHERE \(whereClauses.joined(separator: " AND "));")
            case .addedInTarget:
                guard includeDeletes, let tRow = row.targetRow, !diff.keyColumns.isEmpty else { continue }
                let whereClauses = diff.keyColumns.compactMap { keyCol -> String? in
                    guard let idx = diff.columns.firstIndex(where: { $0.caseInsensitiveCompare(keyCol) == .orderedSame }) else {
                        return nil
                    }
                    let val = tRow[idx]
                    if case .null = val {
                        return "\(dialect.quoteIdentifier(keyCol)) IS NULL"
                    }
                    return "\(dialect.quoteIdentifier(keyCol)) = \(dialect.formatLiteral(val))"
                }
                guard !whereClauses.isEmpty else { continue }
                statements.append("DELETE FROM \(qualified) WHERE \(whereClauses.joined(separator: " AND "));")
            }
        }

        if statements.isEmpty {
            return "-- Source and target rows match (0 sync statements needed)."
        }
        return statements.joined(separator: "\n")
    }
}
