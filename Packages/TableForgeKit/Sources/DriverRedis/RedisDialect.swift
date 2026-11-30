import Foundation
import TableForgeCore

public struct RedisDialect: SQLDialect, Sendable {
    public let kind: DatabaseKind = .redis

    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        let escaped = identifier.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    public func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .integer(let v):
            return String(v)
        case .real(let v):
            return String(v)
        case .boolean(let v):
            return v ? "1" : "0"
        case .text(let s):
            return "'\(s.replacingOccurrences(of: "'", with: "''"))'"
        case .blob(let data):
            return "'\(data.base64EncodedString())'"
        }
    }

    public func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        "GET \(quoteIdentifier(table))"
    }

    public func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String {
        "EXISTS \(quoteIdentifier(table))"
    }
}
