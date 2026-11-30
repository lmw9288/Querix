import Foundation

public enum ExportFormat: String, CaseIterable, Sendable {
    case csv = "CSV"
    case json = "JSON"
    case sqlInsert = "SQL INSERT"
    case markdown = "Markdown Table"

    public var fileExtension: String {
        switch self {
        case .csv: return "csv"
        case .json: return "json"
        case .sqlInsert: return "sql"
        case .markdown: return "md"
        }
    }
}

public enum ResultExporter {
    public static func export(
        result: QueryResult,
        format: ExportFormat,
        tableName: String? = nil,
        dialect: (any SQLDialect)? = nil
    ) -> String {
        switch format {
        case .csv:
            return exportCSV(result: result)
        case .json:
            return exportJSON(result: result)
        case .sqlInsert:
            return exportSQLInsert(
                result: result,
                tableName: tableName ?? result.sourceTable ?? "exported_table",
                dialect: dialect
            )
        case .markdown:
            return exportMarkdown(result: result)
        }
    }

    public static func exportMarkdown(result: QueryResult) -> String {
        guard !result.columns.isEmpty else { return "" }
        let escapeMD: (String) -> String = { raw in
            raw
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let header = "| " + result.columns.map { escapeMD($0.name) }.joined(separator: " | ") + " |"
        let sep = "| " + result.columns.map { _ in "---" }.joined(separator: " | ") + " |"
        var lines = [header, sep]
        for row in result.rows {
            let cells = (0..<result.columns.count).map { idx -> String in
                guard idx < row.count else { return "" }
                return escapeMD(row[idx].displayText)
            }
            lines.append("| " + cells.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    public static func exportCSV(result: QueryResult) -> String {
        var lines: [String] = []
        lines.append(result.columns.map { escapeCSV($0.name) }.joined(separator: ","))
        for row in result.rows {
            let cells = row.map { cell -> String in
                switch cell {
                case .null:
                    return ""
                default:
                    return escapeCSV(cell.displayText)
                }
            }
            lines.append(cells.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    public static func exportJSON(result: QueryResult) -> String {
        var objects: [[String: Any]] = []
        for row in result.rows {
            var dict: [String: Any] = [:]
            for (idx, col) in result.columns.enumerated() where idx < row.count {
                switch row[idx] {
                case .null:
                    dict[col.name] = NSNull()
                case .integer(let v):
                    dict[col.name] = v
                case .real(let v):
                    dict[col.name] = v
                case .text(let v):
                    dict[col.name] = v
                case .boolean(let v):
                    dict[col.name] = v
                case .blob(let data):
                    dict[col.name] = data.base64EncodedString()
                }
            }
            objects.append(dict)
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys]
        ), let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    public static func exportSQLInsert(
        result: QueryResult,
        tableName: String,
        dialect: (any SQLDialect)?
    ) -> String {
        let quote: (String) -> String = { name in
            dialect?.quoteIdentifier(name) ?? "\"\(name.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        let formatVal: (CellValue) -> String = { value in
            if let dialect {
                return dialect.formatLiteral(value)
            }
            switch value {
            case .null: return "NULL"
            case .integer(let v): return String(v)
            case .real(let v): return String(v)
            case .boolean(let v): return v ? "1" : "0"
            case .text(let v): return "'\(v.replacingOccurrences(of: "'", with: "''"))'"
            case .blob(let data): return "X'\(data.map { String(format: "%02X", $0) }.joined())'"
            }
        }

        let colList = result.columns.map { quote($0.name) }.joined(separator: ", ")
        let target = quote(tableName)
        return result.rows.map { row in
            let vals = row.map(formatVal).joined(separator: ", ")
            return "INSERT INTO \(target) (\(colList)) VALUES (\(vals));"
        }.joined(separator: "\n")
    }

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }
}
