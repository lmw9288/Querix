import Foundation
import TableForgeCore

public struct DuckDBDialect: SQLDialect, Sendable {
    public let kind: DatabaseKind = .duckdb

    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        let escaped = identifier.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    public func formatLiteral(_ value: CellValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .integer(let v):
            return String(v)
        case .real(let v):
            return v.isFinite ? String(v) : "NULL"
        case .boolean(let v):
            return v ? "TRUE" : "FALSE"
        case .text(let s):
            return "'\(s.replacingOccurrences(of: "'", with: "''"))'"
        case .blob(let data):
            return "'\\x\(data.map { String(format: "%02x", $0) }.joined())'::BLOB"
        }
    }

    public func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        let spec = TableFilterSpec(legacyFilter: filter)
        let sorts = sort.map { [$0] } ?? []
        return buildSelectQuery(table: table, schema: schema, filterSpec: spec, sorts: sorts, page: page)
    }

    public func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String {
        buildCountQuery(table: table, schema: schema, filterSpec: TableFilterSpec(legacyFilter: filter))
    }
}
