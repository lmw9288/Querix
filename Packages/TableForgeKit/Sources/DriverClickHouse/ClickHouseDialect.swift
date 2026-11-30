import Foundation
import TableForgeCore

public struct ClickHouseDialect: SQLDialect, Sendable {
    public let kind: DatabaseKind = .clickhouse

    public init() {}

    public func quoteIdentifier(_ identifier: String) -> String {
        let escaped = identifier.replacingOccurrences(of: "`", with: "``")
        return "`\(escaped)`"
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
            return v ? "true" : "false"
        case .text(let s):
            let escaped = s
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            return "'\(escaped)'"
        case .blob(let data):
            return "unhex('\(data.map { String(format: "%02x", $0) }.joined())')"
        }
    }

    public func buildSelectQuery(
        table: String,
        schema: String?,
        filter: TableFilter?,
        sort: TableSortOrder?,
        page: PageRequest
    ) -> String {
        buildSelectQuery(
            table: table,
            schema: schema,
            filterSpec: TableFilterSpec(legacyFilter: filter),
            sorts: sort.map { [$0] } ?? [],
            page: page
        )
    }

    public func buildCountQuery(
        table: String,
        schema: String?,
        filter: TableFilter?
    ) -> String {
        buildCountQuery(
            table: table,
            schema: schema,
            filterSpec: TableFilterSpec(legacyFilter: filter)
        )
    }
}
