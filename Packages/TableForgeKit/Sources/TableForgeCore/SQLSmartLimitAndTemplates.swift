import Foundation

public struct LiveSQLTemplate: Identifiable, Sendable, Hashable {
    public var id: String { trigger }
    public let trigger: String
    public let title: String
    public let template: String

    public init(trigger: String, title: String, template: String) {
        self.trigger = trigger
        self.title = title
        self.template = template
    }
}

public enum SQLSmartLimitAndTemplates {
    public static let templates: [LiveSQLTemplate] = [
        LiveSQLTemplate(trigger: "sf", title: "SELECT * FROM ... LIMIT", template: "SELECT *\nFROM table_name\nWHERE 1 = 1\nLIMIT 100;"),
        LiveSQLTemplate(trigger: "selc", title: "SELECT COUNT(*)", template: "SELECT COUNT(*) AS total\nFROM table_name;"),
        LiveSQLTemplate(trigger: "agg", title: "GROUP BY Aggregate", template: "SELECT group_col, COUNT(*) AS cnt\nFROM table_name\nGROUP BY group_col\nORDER BY cnt DESC\nLIMIT 50;"),
        LiveSQLTemplate(trigger: "lj", title: "LEFT JOIN Template", template: "SELECT a.*, b.*\nFROM table_a a\nLEFT JOIN table_b b ON b.a_id = a.id\nLIMIT 100;"),
        LiveSQLTemplate(trigger: "cte", title: "WITH CTE Template", template: "WITH filtered AS (\n  SELECT *\n  FROM table_name\n  WHERE created_at >= :start_date\n)\nSELECT * FROM filtered LIMIT 100;"),
        LiveSQLTemplate(trigger: "ins", title: "INSERT INTO Template", template: "INSERT INTO table_name (col1, col2)\nVALUES (:val1, :val2);"),
        LiveSQLTemplate(trigger: "upd", title: "UPDATE WHERE Template", template: "UPDATE table_name\nSET col1 = :new_val\nWHERE id = :id;")
    ]

    public static func expandAbbreviation(_ word: String) -> String? {
        let lower = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return templates.first(where: { $0.trigger == lower })?.template
    }

    /// Wraps or appends a safe LIMIT on unbounded `SELECT` queries so accidental huge scans don't exhaust memory.
    public static func applyDefaultRowLimitIfNeeded(
        sql: String,
        defaultLimit: Int,
        kind: DatabaseKind
    ) -> (sql: String, wasAutoLimited: Bool) {
        guard defaultLimit > 0 else { return (sql, false) }
        guard kind != .redis && kind != .mongodb else { return (sql, false) }

        let trimmed = sql.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("SELECT ") || upper.hasPrefix("WITH ") else {
            return (sql, false)
        }

        // Do not alter queries that already specify LIMIT / FETCH / INTO OUTFILE / EXPLAIN / SHOW.
        if upper.range(of: "\\bLIMIT\\s+\\d+", options: .regularExpression) != nil
            || upper.range(of: "\\bFETCH\\s+(FIRST|NEXT)\\b", options: .regularExpression) != nil
            || upper.contains(" INTO ") {
            return (sql, false)
        }

        return ("\(trimmed) LIMIT \(defaultLimit);", true)
    }
}
