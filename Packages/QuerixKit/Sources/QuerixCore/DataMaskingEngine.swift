import Foundation

public enum DataMaskingEngine {
    public static let defaultRules: [DataMaskingRule] = [
        DataMaskingRule(columnPattern: "*password*", strategy: .redact, isEnabled: true),
        DataMaskingRule(columnPattern: "*secret*", strategy: .redact, isEnabled: true),
        DataMaskingRule(columnPattern: "*token*", strategy: .partial, isEnabled: true),
        DataMaskingRule(columnPattern: "*phone*", strategy: .partial, isEnabled: true),
        DataMaskingRule(columnPattern: "*mobile*", strategy: .partial, isEnabled: true),
        DataMaskingRule(columnPattern: "*email*", strategy: .partial, isEnabled: true),
        DataMaskingRule(columnPattern: "*id_card*", strategy: .partial, isEnabled: true),
        DataMaskingRule(columnPattern: "*ssn*", strategy: .redact, isEnabled: true)
    ]

    public static func matchingRule(for columnName: String, in rules: [DataMaskingRule]) -> DataMaskingRule? {
        let lowerCol = columnName.lowercased()
        for rule in rules where rule.isEnabled {
            let pat = rule.columnPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pat.isEmpty else { continue }
            if matchesWildcard(lowerCol, pattern: pat) {
                return rule
            }
        }
        return nil
    }

    public static func mask(value: CellValue, columnName: String, rules: [DataMaskingRule]) -> CellValue {
        guard !value.isNull, let rule = matchingRule(for: columnName, in: rules) else {
            return value
        }
        let raw = value.displayText
        return .text(applyStrategy(rule.strategy, to: raw))
    }

    public static func mask(result: QueryResult, rules: [DataMaskingRule]) -> QueryResult {
        let activeRules = rules.filter(\.isEnabled)
        guard !activeRules.isEmpty else { return result }

        let matchedRulesByIndex: [DataMaskingRule?] = result.columns.map { matchingRule(for: $0.name, in: activeRules) }
        guard matchedRulesByIndex.contains(where: { $0 != nil }) else {
            return result
        }

        let maskedRows = result.rows.map { row in
            row.enumerated().map { idx, val -> CellValue in
                guard idx < matchedRulesByIndex.count,
                      let rule = matchedRulesByIndex[idx],
                      !val.isNull else {
                    return val
                }
                return .text(applyStrategy(rule.strategy, to: val.displayText))
            }
        }

        return QueryResult(
            id: result.id,
            columns: result.columns,
            rows: maskedRows,
            totalRowCount: result.totalRowCount,
            affectedRows: result.affectedRows,
            executionTimeMs: result.executionTimeMs,
            executedSQL: result.executedSQL,
            sourceTable: result.sourceTable,
            primaryKeyColumns: result.primaryKeyColumns
        )
    }

    public static func applyStrategy(_ strategy: MaskingStrategy, to raw: String) -> String {
        switch strategy {
        case .redact:
            return "••••••••"
        case .hash:
            // Deterministic lightweight masked fingerprint so same values match visually without exposing plaintext.
            var hash: UInt64 = 14695981039346656037
            for b in raw.utf8 {
                hash ^= UInt64(b)
                hash &*= 1099511628211
            }
            return String(format: "#%08llX", hash & 0xFFFFFFFF)
        case .partial:
            if let atIndex = raw.firstIndex(of: "@") {
                let local = String(raw[..<atIndex])
                let domain = String(raw[atIndex...])
                let prefix = String(local.prefix(1))
                return "\(prefix)***\(domain)"
            }
            let count = raw.count
            if count <= 2 { return String(repeating: "*", count: max(1, count)) }
            if count <= 6 {
                return "\(raw.prefix(1))\(String(repeating: "*", count: count - 2))\(raw.suffix(1))"
            }
            return "\(raw.prefix(3))****\(raw.suffix(min(4, max(2, count / 4))))"
        }
    }

    private static func matchesWildcard(_ text: String, pattern: String) -> Bool {
        if !pattern.contains("*") {
            return text == pattern
        }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
        return text.range(of: "^\(escaped)$", options: .regularExpression) != nil
    }
}
