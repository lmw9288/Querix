import Foundation
import TableForgeCore

public struct MongoDialect: SQLDialect, Sendable {
    public let kind: DatabaseKind = .mongodb

    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        identifier
    }

    public func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null: return "null"
        case .integer(let v): return String(v)
        case .real(let v): return v.isFinite ? String(v) : "null"
        case .boolean(let v): return v ? "true" : "false"
        case .text(let s):
            let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        case .blob(let data):
            return "\"\(data.base64EncodedString())\""
        }
    }

    public func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        "db.\(table).find({})"
    }

    public func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String {
        "db.\(table).countDocuments({})"
    }
}
