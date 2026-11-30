import Foundation

public struct ExplainPlanNode: Identifiable, Sendable, Hashable {
    public let id: UUID
    public var operation: String
    public var target: String?
    public var detail: String?
    public var estimatedRows: Double?
    public var actualRows: Double?
    public var totalCost: Double?
    public var actualTimeMs: Double?
    public var isFullScan: Bool
    public var children: [ExplainPlanNode]

    public init(
        id: UUID = UUID(),
        operation: String,
        target: String? = nil,
        detail: String? = nil,
        estimatedRows: Double? = nil,
        actualRows: Double? = nil,
        totalCost: Double? = nil,
        actualTimeMs: Double? = nil,
        isFullScan: Bool = false,
        children: [ExplainPlanNode] = []
    ) {
        self.id = id
        self.operation = operation
        self.target = target
        self.detail = detail
        self.estimatedRows = estimatedRows
        self.actualRows = actualRows
        self.totalCost = totalCost
        self.actualTimeMs = actualTimeMs
        self.isFullScan = isFullScan
        self.children = children
    }
}

public struct ExplainPlanSummary: Sendable, Hashable {
    public var roots: [ExplainPlanNode]
    public var executionTimeMs: Double?
    public var planningTimeMs: Double?
    public var hasFullTableScan: Bool

    public var flattenedCount: Int {
        func countNodes(_ nodes: [ExplainPlanNode]) -> Int {
            nodes.reduce(0) { $0 + 1 + countNodes($1.children) }
        }
        return countNodes(roots)
    }

    public var maxCostOrTime: Double {
        func maxVal(_ nodes: [ExplainPlanNode]) -> Double {
            var best = 0.0
            for n in nodes {
                best = max(best, n.actualTimeMs ?? n.totalCost ?? n.estimatedRows ?? 0)
                best = max(best, maxVal(n.children))
            }
            return best
        }
        return max(1.0, maxVal(roots))
    }
}

public enum ExplainPlanParser {
    public static func parse(result: QueryResult, kind: DatabaseKind) -> ExplainPlanSummary? {
        switch kind {
        case .sqlite:
            return parseSQLite(result: result)
        case .postgresql:
            if let text = result.rows.first?.first?.nonEmptyString,
               let summary = parsePostgresJSON(text) {
                return summary
            }
            return parseFallbackRows(result: result)
        case .mysql:
            if let text = result.rows.first?.first?.nonEmptyString,
               let summary = parseMySQLJSON(text) {
                return summary
            }
            return parseFallbackRows(result: result)
        case .duckdb, .redis, .clickhouse, .mongodb:
            return parseFallbackRows(result: result)
        }
    }

    public static func parseSQLite(result: QueryResult) -> ExplainPlanSummary? {
        guard !result.rows.isEmpty else { return nil }
        // SQLite EXPLAIN QUERY PLAN columns: id, parent, notused, detail
        var nodesByID: [Int64: ExplainPlanNode] = [:]
        var parentByID: [Int64: Int64] = [:]
        var order: [Int64] = []

        for row in result.rows where row.count >= 4 {
            guard let id = row[0].int64Value, let parent = row[1].int64Value else { continue }
            let detail = row[3].displayText
            let isScan = detail.uppercased().contains("SCAN ") && !detail.uppercased().contains("USING INDEX") && !detail.uppercased().contains("USING COVERING INDEX")
            let op = detail.split(separator: "(").first.map(String.init) ?? detail
            nodesByID[id] = ExplainPlanNode(
                operation: op.trimmingCharacters(in: .whitespaces),
                detail: detail,
                isFullScan: isScan
            )
            parentByID[id] = parent
            order.append(id)
        }

        guard !order.isEmpty else {
            return parseFallbackRows(result: result)
        }

        // Attach children bottom-up in reverse insertion order.
        for id in order.reversed() {
            guard let node = nodesByID[id], let parent = parentByID[id], parent != 0, var parentNode = nodesByID[parent] else {
                continue
            }
            parentNode.children.insert(node, at: 0)
            nodesByID[parent] = parentNode
        }

        let roots = order.compactMap { id -> ExplainPlanNode? in
            let p = parentByID[id] ?? 0
            return p == 0 ? nodesByID[id] : nil
        }
        return ExplainPlanSummary(
            roots: roots,
            executionTimeMs: result.executionTimeMs,
            planningTimeMs: nil,
            hasFullTableScan: containsFullScan(roots)
        )
    }

    public static func parsePostgresJSON(_ jsonText: String) -> ExplainPlanSummary? {
        guard let data = jsonText.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }

        let topDict: [String: Any]?
        if let arr = raw as? [[String: Any]] {
            topDict = arr.first
        } else if let dict = raw as? [String: Any] {
            topDict = dict
        } else {
            return nil
        }

        guard let topDict, let planDict = topDict["Plan"] as? [String: Any] else { return nil }
        let root = decodePostgresPlanNode(planDict)
        let execTime = (topDict["Execution Time"] as? NSNumber)?.doubleValue
        let planTime = (topDict["Planning Time"] as? NSNumber)?.doubleValue
        return ExplainPlanSummary(
            roots: [root],
            executionTimeMs: execTime,
            planningTimeMs: planTime,
            hasFullTableScan: containsFullScan([root])
        )
    }

    private static func decodePostgresPlanNode(_ dict: [String: Any]) -> ExplainPlanNode {
        let nodeType = dict["Node Type"] as? String ?? "Plan Node"
        let rel = dict["Relation Name"] as? String
        let alias = dict["Alias"] as? String
        let target: String? = {
            if let rel, let alias, alias != rel { return "\(rel) (\(alias))" }
            return rel
        }()
        let filter = dict["Filter"] as? String ?? dict["Index Cond"] as? String ?? dict["Hash Cond"] as? String
        let idxName = dict["Index Name"] as? String
        let detailParts = [idxName.map { "Index: \($0)" }, filter].compactMap { $0 }
        let detail = detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")

        let estRows = (dict["Plan Rows"] as? NSNumber)?.doubleValue
        let actualRows = (dict["Actual Rows"] as? NSNumber)?.doubleValue
        let totalCost = (dict["Total Cost"] as? NSNumber)?.doubleValue
        let actualTime = (dict["Actual Total Time"] as? NSNumber)?.doubleValue
        let isScan = nodeType == "Seq Scan"
        let childDicts = dict["Plans"] as? [[String: Any]] ?? []
        return ExplainPlanNode(
            operation: nodeType,
            target: target,
            detail: detail,
            estimatedRows: estRows,
            actualRows: actualRows,
            totalCost: totalCost,
            actualTimeMs: actualTime,
            isFullScan: isScan,
            children: childDicts.map(decodePostgresPlanNode)
        )
    }

    public static func parseMySQLJSON(_ jsonText: String) -> ExplainPlanSummary? {
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryBlock = dict["query_block"] as? [String: Any] else { return nil }
        let root = decodeMySQLBlock(queryBlock, title: "Query Block")
        return ExplainPlanSummary(
            roots: [root],
            executionTimeMs: nil,
            planningTimeMs: nil,
            hasFullTableScan: containsFullScan([root])
        )
    }

    private static func decodeMySQLBlock(_ dict: [String: Any], title: String) -> ExplainPlanNode {
        var children: [ExplainPlanNode] = []
        if let table = dict["table"] as? [String: Any] {
            children.append(decodeMySQLTable(table))
        }
        if let nestedLoop = dict["nested_loop"] as? [[String: Any]] {
            for item in nestedLoop {
                if let t = item["table"] as? [String: Any] {
                    children.append(decodeMySQLTable(t))
                } else {
                    children.append(decodeMySQLBlock(item, title: "Nested Loop"))
                }
            }
        }
        if let grouping = dict["grouping_operation"] as? [String: Any] {
            children.append(decodeMySQLBlock(grouping, title: "GROUP BY"))
        }
        if let ordering = dict["ordering_operation"] as? [String: Any] {
            children.append(decodeMySQLBlock(ordering, title: "ORDER BY"))
        }

        let costInfo = dict["cost_info"] as? [String: Any]
        let cost = (costInfo?["query_cost"] as? String).flatMap(Double.init)
            ?? (costInfo?["query_cost"] as? NSNumber)?.doubleValue
        return ExplainPlanNode(
            operation: title,
            totalCost: cost,
            children: children
        )
    }

    private static func decodeMySQLTable(_ table: [String: Any]) -> ExplainPlanNode {
        let name = table["table_name"] as? String ?? "table"
        let access = table["access_type"] as? String ?? "unknown"
        let rows = (table["rows_examined_per_scan"] as? NSNumber)?.doubleValue
            ?? (table["rows_produced_per_join"] as? NSNumber)?.doubleValue
        let keyUsed = table["key"] as? String
        let detail = [keyUsed.map { "Key: \($0)" }, table["attached_condition"] as? String].compactMap { $0 }.joined(separator: " · ")
        let costInfo = table["cost_info"] as? [String: Any]
        let cost = (costInfo?["read_cost"] as? String).flatMap(Double.init)
            ?? (costInfo?["read_cost"] as? NSNumber)?.doubleValue
        return ExplainPlanNode(
            operation: "Access: \(access)",
            target: name,
            detail: detail.isEmpty ? nil : detail,
            estimatedRows: rows,
            totalCost: cost,
            isFullScan: access.uppercased() == "ALL"
        )
    }

    private static func parseFallbackRows(result: QueryResult) -> ExplainPlanSummary? {
        guard !result.rows.isEmpty else { return nil }
        let nodes: [ExplainPlanNode] = result.rows.map { row in
            let text = row.map(\.displayText).joined(separator: " | ")
            let upper = text.uppercased()
            let isScan = upper.contains("SEQ SCAN") || upper.contains("| ALL |")
            return ExplainPlanNode(operation: text, isFullScan: isScan)
        }
        return ExplainPlanSummary(
            roots: nodes,
            executionTimeMs: result.executionTimeMs,
            planningTimeMs: nil,
            hasFullTableScan: containsFullScan(nodes)
        )
    }

    private static func containsFullScan(_ nodes: [ExplainPlanNode]) -> Bool {
        for n in nodes {
            if n.isFullScan || containsFullScan(n.children) { return true }
        }
        return false
    }
}
