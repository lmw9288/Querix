import Foundation
import TableForgeCore

public struct SQLiteDialect: SQLDialect, Sendable {
    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        "\"\(identifier.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    public func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .integer(let v):
            return String(v)
        case .real(let v):
            if v.isNaN || v.isInfinite {
                return "NULL"
            }
            return String(v)
        case .boolean(let v):
            return v ? "1" : "0"
        case .text(let v):
            return "'\(v.replacingOccurrences(of: "'", with: "''"))'"
        case .blob(let data):
            let hex = data.map { String(format: "%02X", $0) }.joined()
            return "X'\(hex)'"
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
        if !whereClause.isEmpty {
            parts.append(whereClause)
        }
        if let sort {
            let dir = sort.ascending ? "ASC" : "DESC"
            parts.append("ORDER BY \(quoteIdentifier(sort.column)) \(dir)")
        }
        parts.append("LIMIT \(page.limit) OFFSET \(page.offset)")
        return parts.joined(separator: " ")
    }

    public func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String {
        var parts = ["SELECT COUNT(*) FROM \(qualifiedTableName(table: table, schema: schema))"]
        let whereClause = buildWhereClause(filter)
        if !whereClause.isEmpty {
            parts.append(whereClause)
        }
        return parts.joined(separator: " ")
    }
}
