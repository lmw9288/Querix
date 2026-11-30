import Foundation
import TableForgeCore

public struct MySQLDialect: SQLDialect, Sendable {
    public var textCastType: String { "CHAR" }
    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        "`\(identifier.replacingOccurrences(of: "`", with: "``"))`"
    }

    public func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null: return "NULL"
        case .integer(let v): return String(v)
        case .real(let v): return (v.isNaN || v.isInfinite) ? "NULL" : String(v)
        case .boolean(let v): return v ? "TRUE" : "FALSE"
        case .text(let v):
            let escaped = v
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "''")
            return "'\(escaped)'"
        case .blob(let data):
            return "X'\(data.map { String(format: "%02X", $0) }.joined())'"
        }
    }

    public func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        var parts = ["SELECT * FROM \(qualifiedTableName(table: table, schema: schema))"]
        let whereClause = buildWhereClause(filter)
        if !whereClause.isEmpty { parts.append(whereClause) }
        if let sort {
            parts.append("ORDER BY \(quoteIdentifier(sort.column)) \(sort.ascending ? "ASC" : "DESC")")
        }
        parts.append("LIMIT \(page.limit) OFFSET \(page.offset)")
        return parts.joined(separator: " ")
    }

    public func buildCountQuery(table: String, schema: String?, filter: TableFilter?) -> String {
        var parts = ["SELECT COUNT(*) FROM \(qualifiedTableName(table: table, schema: schema))"]
        let whereClause = buildWhereClause(filter)
        if !whereClause.isEmpty { parts.append(whereClause) }
        return parts.joined(separator: " ")
    }
}
