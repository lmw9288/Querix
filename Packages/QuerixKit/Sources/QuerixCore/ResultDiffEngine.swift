import Foundation

public struct ResultRowDiff: Identifiable, Sendable, Hashable {
    public enum Status: String, Sendable, Hashable {
        case added
        case removed
        case modified
        case unchanged
    }

    public let id: UUID
    public var rowKey: String
    public var status: Status
    public var changedColumns: [String]
    public var baselineRow: [CellValue]?
    public var targetRow: [CellValue]?

    public init(
        id: UUID = UUID(),
        rowKey: String,
        status: Status,
        changedColumns: [String] = [],
        baselineRow: [CellValue]? = nil,
        targetRow: [CellValue]? = nil
    ) {
        self.id = id
        self.rowKey = rowKey
        self.status = status
        self.changedColumns = changedColumns
        self.baselineRow = baselineRow
        self.targetRow = targetRow
    }
}

public struct ResultDiffSummary: Sendable, Hashable {
    public var columns: [String]
    public var diffs: [ResultRowDiff]
    public var addedCount: Int
    public var removedCount: Int
    public var modifiedCount: Int
    public var unchangedCount: Int
}

public enum ResultDiffEngine {
    public static func compare(baseline: QueryResult, target: QueryResult) -> ResultDiffSummary {
        let baseCols = baseline.columns.map(\.name)
        let targetCols = target.columns.map(\.name)
        let allColumns = Array(NSOrderedSet(array: baseCols + targetCols)) as? [String] ?? baseCols

        let pkCols = !baseline.primaryKeyColumns.isEmpty ? baseline.primaryKeyColumns : target.primaryKeyColumns
        let keyColumnNames: [String] = !pkCols.isEmpty ? pkCols : (baseCols.first.map { [$0] } ?? [])

        func rowKey(for row: [CellValue], columns: [String], index: Int) -> String {
            let indices = keyColumnNames.compactMap { name in
                columns.firstIndex { $0.caseInsensitiveCompare(name) == .orderedSame }
            }
            guard !indices.isEmpty else { return "#\(index)" }
            let joined = indices.map { idx in
                idx < row.count ? row[idx].displayText : "NULL"
            }.joined(separator: "|")
            return joined.isEmpty ? "#\(index)" : joined
        }

        var baseByKey: [String: [CellValue]] = [:]
        var baseOrder: [String] = []
        for (idx, row) in baseline.rows.enumerated() {
            var k = rowKey(for: row, columns: baseCols, index: idx)
            if baseByKey[k] != nil { k += "@\(idx)" }
            baseByKey[k] = row
            baseOrder.append(k)
        }

        var targetByKey: [String: [CellValue]] = [:]
        var targetOrder: [String] = []
        for (idx, row) in target.rows.enumerated() {
            var k = rowKey(for: row, columns: targetCols, index: idx)
            if targetByKey[k] != nil { k += "@\(idx)" }
            targetByKey[k] = row
            targetOrder.append(k)
        }

        let orderedKeys = Array(NSOrderedSet(array: baseOrder + targetOrder)) as? [String] ?? []
        var diffs: [ResultRowDiff] = []
        var added = 0
        var removed = 0
        var modified = 0
        var unchanged = 0

        for key in orderedKeys {
            let bRow = baseByKey[key]
            let tRow = targetByKey[key]
            switch (bRow, tRow) {
            case (nil, let t?):
                added += 1
                diffs.append(ResultRowDiff(rowKey: key, status: .added, targetRow: t))
            case (let b?, nil):
                removed += 1
                diffs.append(ResultRowDiff(rowKey: key, status: .removed, baselineRow: b))
            case (let b?, let t?):
                var changedCols: [String] = []
                for colName in allColumns {
                    let bVal = value(for: colName, in: b, columns: baseCols)
                    let tVal = value(for: colName, in: t, columns: targetCols)
                    if bVal != tVal {
                        changedCols.append(colName)
                    }
                }
                if changedCols.isEmpty {
                    unchanged += 1
                    diffs.append(ResultRowDiff(rowKey: key, status: .unchanged, baselineRow: b, targetRow: t))
                } else {
                    modified += 1
                    diffs.append(ResultRowDiff(rowKey: key, status: .modified, changedColumns: changedCols, baselineRow: b, targetRow: t))
                }
            case (nil, nil):
                break
            }
        }

        return ResultDiffSummary(
            columns: allColumns,
            diffs: diffs,
            addedCount: added,
            removedCount: removed,
            modifiedCount: modified,
            unchangedCount: unchanged
        )
    }

    private static func value(for columnName: String, in row: [CellValue], columns: [String]) -> CellValue? {
        guard let idx = columns.firstIndex(where: { $0.caseInsensitiveCompare(columnName) == .orderedSame }),
              idx < row.count else {
            return nil
        }
        return row[idx]
    }
}
