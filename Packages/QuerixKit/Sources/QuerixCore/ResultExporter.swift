import Foundation

public enum ExportFormat: String, CaseIterable, Sendable {
    case csv = "CSV"
    case json = "JSON"
    case jsonl = "JSON Lines (.jsonl)"
    case xlsx = "Excel (.xlsx)"
    case sqlInsert = "SQL INSERT"
    case sqlUpdate = "SQL UPDATE"
    case sqlUpsert = "SQL UPSERT"
    case markdown = "Markdown Table"

    public var fileExtension: String {
        switch self {
        case .csv: return "csv"
        case .json: return "json"
        case .jsonl: return "jsonl"
        case .xlsx: return "xlsx"
        case .sqlInsert, .sqlUpdate, .sqlUpsert: return "sql"
        case .markdown: return "md"
        }
    }

    public var isBinary: Bool {
        self == .xlsx
    }
}

public enum ResultExporter {
    public static func export(
        result: QueryResult,
        format: ExportFormat,
        tableName: String? = nil,
        primaryKeys: [String] = [],
        dialect: (any SQLDialect)? = nil,
        kind: DatabaseKind = .sqlite
    ) -> String {
        let resolvedTable = tableName ?? result.sourceTable ?? "exported_table"
        let resolvedPKs = primaryKeys.isEmpty ? result.primaryKeyColumns : primaryKeys
        switch format {
        case .csv:
            return exportCSV(result: result)
        case .json:
            return exportJSON(result: result)
        case .jsonl:
            return exportJSONLines(result: result)
        case .xlsx:
            // Binary representation should be retrieved via exportData; return CSV fallback if asked as String.
            return exportCSV(result: result)
        case .sqlInsert:
            return exportSQLInsert(result: result, tableName: resolvedTable, dialect: dialect)
        case .sqlUpdate:
            return exportSQLUpdate(result: result, tableName: resolvedTable, primaryKeys: resolvedPKs, dialect: dialect)
        case .sqlUpsert:
            return exportSQLUpsert(result: result, tableName: resolvedTable, primaryKeys: resolvedPKs, dialect: dialect, kind: kind)
        case .markdown:
            return exportMarkdown(result: result)
        }
    }

    public static func exportData(
        result: QueryResult,
        format: ExportFormat,
        tableName: String? = nil,
        primaryKeys: [String] = [],
        dialect: (any SQLDialect)? = nil,
        kind: DatabaseKind = .sqlite
    ) -> Data {
        if format == .xlsx {
            return exportXLSX(result: result, sheetName: tableName ?? result.sourceTable ?? "Sheet1")
        }
        let text = export(
            result: result,
            format: format,
            tableName: tableName,
            primaryKeys: primaryKeys,
            dialect: dialect,
            kind: kind
        )
        return text.data(using: .utf8) ?? Data()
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

    public static func exportTSV(result: QueryResult, includeHeaders: Bool = false) -> String {
        let sanitizeTSV: (String) -> String = { raw in
            raw
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        var lines: [String] = []
        if includeHeaders {
            lines.append(result.columns.map { sanitizeTSV($0.name) }.joined(separator: "\t"))
        }
        for row in result.rows {
            let cells = (0..<result.columns.count).map { idx -> String in
                guard idx < row.count else { return "" }
                if case .null = row[idx] { return "" }
                return sanitizeTSV(row[idx].displayText)
            }
            lines.append(cells.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    public static func exportJSON(result: QueryResult) -> String {
        let objects = rowDictionaries(result: result)
        guard let data = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys]
        ), let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    public static func exportJSONLines(result: QueryResult) -> String {
        let objects = rowDictionaries(result: result)
        return objects.compactMap { obj -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else {
                return nil
            }
            return str
        }.joined(separator: "\n")
    }

    private static func rowDictionaries(result: QueryResult) -> [[String: Any]] {
        var objects: [[String: Any]] = []
        for row in result.rows {
            var dict: [String: Any] = [:]
            for (idx, col) in result.columns.enumerated() where idx < row.count {
                switch row[idx] {
                case .null: dict[col.name] = NSNull()
                case .integer(let v): dict[col.name] = v
                case .real(let v): dict[col.name] = v
                case .text(let v): dict[col.name] = v
                case .boolean(let v): dict[col.name] = v
                case .blob(let data): dict[col.name] = data.base64EncodedString()
                }
            }
            objects.append(dict)
        }
        return objects
    }

    public static func exportSQLInsert(
        result: QueryResult,
        tableName: String,
        dialect: (any SQLDialect)?
    ) -> String {
        let quote: (String) -> String = { quoteName($0, dialect: dialect) }
        let formatVal: (CellValue) -> String = { formatLiteral($0, dialect: dialect) }

        let colList = result.columns.map { quote($0.name) }.joined(separator: ", ")
        let target = quote(tableName)
        return result.rows.map { row in
            let vals = row.map(formatVal).joined(separator: ", ")
            return "INSERT INTO \(target) (\(colList)) VALUES (\(vals));"
        }.joined(separator: "\n")
    }

    public static func exportSQLUpdate(
        result: QueryResult,
        tableName: String,
        primaryKeys: [String],
        dialect: (any SQLDialect)?
    ) -> String {
        guard !result.columns.isEmpty else { return "" }
        let target = quoteName(tableName, dialect: dialect)
        let effectivePKs = primaryKeys.filter { pk in result.columns.contains(where: { $0.name == pk }) }
        let keyCols = effectivePKs.isEmpty ? [result.columns[0].name] : effectivePKs

        return result.rows.map { row in
            var setClauses: [String] = []
            var whereClauses: [String] = []
            for (idx, col) in result.columns.enumerated() where idx < row.count {
                let quotedCol = quoteName(col.name, dialect: dialect)
                let val = row[idx]
                if keyCols.contains(col.name) {
                    if val.isNull {
                        whereClauses.append("\(quotedCol) IS NULL")
                    } else {
                        whereClauses.append("\(quotedCol) = \(formatLiteral(val, dialect: dialect))")
                    }
                } else {
                    setClauses.append("\(quotedCol) = \(formatLiteral(val, dialect: dialect))")
                }
            }
            if setClauses.isEmpty {
                setClauses = result.columns.enumerated().compactMap { idx, col in
                    guard idx < row.count else { return nil }
                    return "\(quoteName(col.name, dialect: dialect)) = \(formatLiteral(row[idx], dialect: dialect))"
                }
            }
            return "UPDATE \(target) SET \(setClauses.joined(separator: ", ")) WHERE \(whereClauses.joined(separator: " AND "));"
        }.joined(separator: "\n")
    }

    public static func exportSQLUpsert(
        result: QueryResult,
        tableName: String,
        primaryKeys: [String],
        dialect: (any SQLDialect)?,
        kind: DatabaseKind
    ) -> String {
        guard !result.columns.isEmpty else { return "" }
        let target = quoteName(tableName, dialect: dialect)
        let colList = result.columns.map { quoteName($0.name, dialect: dialect) }.joined(separator: ", ")
        let effectivePKs = primaryKeys.filter { pk in result.columns.contains(where: { $0.name == pk }) }
        let keyCols = effectivePKs.isEmpty ? [result.columns[0].name] : effectivePKs
        let nonKeyCols = result.columns.map(\.name).filter { !keyCols.contains($0) }
        let updateCols = nonKeyCols.isEmpty ? keyCols : nonKeyCols

        return result.rows.map { row in
            let vals = row.map { formatLiteral($0, dialect: dialect) }.joined(separator: ", ")
            switch kind {
            case .mysql:
                let assignments = updateCols.map {
                    let q = quoteName($0, dialect: dialect)
                    return "\(q) = VALUES(\(q))"
                }.joined(separator: ", ")
                return "INSERT INTO \(target) (\(colList)) VALUES (\(vals)) ON DUPLICATE KEY UPDATE \(assignments);"
            case .postgresql, .sqlite, .duckdb, .redis, .clickhouse, .mongodb:
                let pkClause = keyCols.map { quoteName($0, dialect: dialect) }.joined(separator: ", ")
                let assignments = updateCols.map {
                    let q = quoteName($0, dialect: dialect)
                    return "\(q) = EXCLUDED.\(q)"
                }.joined(separator: ", ")
                return "INSERT INTO \(target) (\(colList)) VALUES (\(vals)) ON CONFLICT (\(pkClause)) DO UPDATE SET \(assignments);"
            }
        }.joined(separator: "\n")
    }

    /// Exports an OOXML `.xlsx` Excel workbook with zero external dependencies.
    public static func exportXLSX(result: QueryResult, sheetName: String = "Sheet1") -> Data {
        let sanitizedSheet = String(
            sheetName
                .replacingOccurrences(of: ":", with: "_")
                .replacingOccurrences(of: "\\", with: "_")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "?", with: "_")
                .replacingOccurrences(of: "*", with: "_")
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
                .prefix(31)
        )
        let safeSheetName = sanitizedSheet.isEmpty ? "Sheet1" : sanitizedSheet

        let xmlEscape: (String) -> String = { s in
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }

        func columnLetter(_ zeroBased: Int) -> String {
            var n = zeroBased + 1
            var chars: [Character] = []
            while n > 0 {
                let rem = (n - 1) % 26
                chars.append(Character(UnicodeScalar(65 + rem)!))
                n = (n - 1) / 26
            }
            return String(chars.reversed())
        }

        var sheetRows = "<row r=\"1\">"
        for (colIdx, col) in result.columns.enumerated() {
            let ref = "\(columnLetter(colIdx))1"
            sheetRows += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(xmlEscape(col.name))</t></is></c>"
        }
        sheetRows += "</row>"

        for (rIdx, row) in result.rows.enumerated() {
            let excelRow = rIdx + 2
            sheetRows += "<row r=\"\(excelRow)\">"
            for (cIdx, val) in row.enumerated() {
                let ref = "\(columnLetter(cIdx))\(excelRow)"
                switch val {
                case .null:
                    continue
                case .integer(let v):
                    sheetRows += "<c r=\"\(ref)\"><v>\(v)</v></c>"
                case .real(let v):
                    if v.isFinite {
                        sheetRows += "<c r=\"\(ref)\"><v>\(v)</v></c>"
                    }
                case .boolean(let b):
                    sheetRows += "<c r=\"\(ref)\" t=\"b\"><v>\(b ? 1 : 0)</v></c>"
                case .text, .blob:
                    sheetRows += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(xmlEscape(val.displayText))</t></is></c>"
                }
            }
            sheetRows += "</row>"
        }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        </Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
            <sheet name="\(xmlEscape(safeSheetName))" sheetId="1" r:id="rId1"/>
          </sheets>
        </workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """
        let worksheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>\(sheetRows)</sheetData>
        </worksheet>
        """

        return OOXMLZipBuilder.buildArchive(entries: [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/worksheets/sheet1.xml", Data(worksheet.utf8))
        ])
    }

    private static func quoteName(_ name: String, dialect: (any SQLDialect)?) -> String {
        dialect?.quoteIdentifier(name) ?? "\"\(name.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func formatLiteral(_ value: CellValue, dialect: (any SQLDialect)?) -> String {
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

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }
}

private enum OOXMLZipBuilder {
    static func buildArchive(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let localOffset = UInt32(archive.count)

            // Local file header (method 0 = STORE)
            appendUInt32(0x04034B50, to: &archive)
            appendUInt16(20, to: &archive)
            appendUInt16(0x0800, to: &archive) // UTF-8 filename flag
            appendUInt16(0, to: &archive)
            appendUInt16(0, to: &archive)
            appendUInt16(0, to: &archive)
            appendUInt32(crc, to: &archive)
            appendUInt32(size, to: &archive)
            appendUInt32(size, to: &archive)
            appendUInt16(UInt16(nameData.count), to: &archive)
            appendUInt16(0, to: &archive)
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory header
            appendUInt32(0x02014B50, to: &centralDirectory)
            appendUInt16(20, to: &centralDirectory)
            appendUInt16(20, to: &centralDirectory)
            appendUInt16(0x0800, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt32(crc, to: &centralDirectory)
            appendUInt32(size, to: &centralDirectory)
            appendUInt32(size, to: &centralDirectory)
            appendUInt16(UInt16(nameData.count), to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt16(0, to: &centralDirectory)
            appendUInt32(0, to: &centralDirectory)
            appendUInt32(localOffset, to: &centralDirectory)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory record
        appendUInt32(0x06054B50, to: &archive)
        appendUInt16(0, to: &archive)
        appendUInt16(0, to: &archive)
        appendUInt16(UInt16(entries.count), to: &archive)
        appendUInt16(UInt16(entries.count), to: &archive)
        appendUInt32(cdSize, to: &archive)
        appendUInt32(cdOffset, to: &archive)
        appendUInt16(0, to: &archive)
        return archive
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        data.append(Data(bytes: &le, count: 2))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        data.append(Data(bytes: &le, count: 4))
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = (crc & 1) == 1 ? UInt32(0xEDB88320) : 0
                crc = (crc >> 1) ^ mask
            }
        }
        return ~crc
    }
}
