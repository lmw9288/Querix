import Foundation

public struct ParsedImportDataset: Sendable, Hashable {
    public var columns: [String]
    public var rows: [[CellValue]]
    public var inferredTypes: [String]

    public var totalRows: Int { rows.count }

    public init(columns: [String], rows: [[CellValue]], inferredTypes: [String]) {
        self.columns = columns
        self.rows = rows
        self.inferredTypes = inferredTypes
    }
}

public enum CSVJSONImporter {
    public static func detectCSVDelimiter(in text: String) -> Character {
        let firstLine = text.split(whereSeparator: \.isNewline).first ?? ""
        let candidates: [Character] = [",", ";", "\t", "|"]
        var best: Character = ","
        var bestCount = 0
        for delim in candidates {
            let count = firstLine.filter { $0 == delim }.count
            if count > bestCount {
                bestCount = count
                best = delim
            }
        }
        return best
    }

    public static func parseCSV(
        _ text: String,
        delimiter: Character? = nil,
        hasHeaderRow: Bool = true
    ) throws -> ParsedImportDataset {
        let normalizedText = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let effectiveDelimiter = delimiter ?? detectCSVDelimiter(in: normalizedText)

        var parsedRows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(normalizedText)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == effectiveDelimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    if !(currentRow.count == 1 && currentRow[0].isEmpty) {
                        parsedRows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !(currentRow.count == 1 && currentRow[0].isEmpty) {
                parsedRows.append(currentRow)
            }
        }

        guard !parsedRows.isEmpty else {
            throw DatabaseError.invalidConfiguration("CSV file is empty.")
        }

        let maxCols = parsedRows.map(\.count).max() ?? 0
        guard maxCols > 0 else {
            throw DatabaseError.invalidConfiguration("No columns detected in CSV.")
        }

        let columns: [String]
        let dataSlice: ArraySlice<[String]>
        if hasHeaderRow {
            let rawHeaders = parsedRows[0]
            columns = (0..<maxCols).map { idx in
                let raw = idx < rawHeaders.count ? rawHeaders[idx].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return raw.isEmpty ? "col_\(idx + 1)" : raw
            }
            dataSlice = parsedRows.dropFirst()
        } else {
            columns = (0..<maxCols).map { "col_\($0 + 1)" }
            dataSlice = parsedRows[...]
        }

        let typedRows: [[CellValue]] = dataSlice.map { row in
            (0..<maxCols).map { idx in
                let raw = idx < row.count ? row[idx] : ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.caseInsensitiveCompare("NULL") == .orderedSame {
                    return .null
                }
                return .text(raw)
            }
        }

        let inferred = inferTypes(columnCount: maxCols, rows: typedRows)
        let coercedRows = coerceRows(typedRows, inferredTypes: inferred)
        return ParsedImportDataset(columns: columns, rows: coercedRows, inferredTypes: inferred)
    }

    public static func parseJSON(_ data: Data) throws -> ParsedImportDataset {
        let object = try JSONSerialization.jsonObject(with: data)
        let records: [[String: Any]]
        if let arr = object as? [[String: Any]] {
            records = arr
        } else if let dict = object as? [String: Any] {
            records = [dict]
        } else {
            throw DatabaseError.invalidConfiguration("JSON import expects an object or array of objects.")
        }
        guard !records.isEmpty else {
            throw DatabaseError.invalidConfiguration("JSON array contains zero records.")
        }

        var orderedColumns: [String] = []
        var seen: Set<String> = []
        for rec in records {
            for key in rec.keys.sorted() where seen.insert(key).inserted {
                orderedColumns.append(key)
            }
        }

        let rows: [[CellValue]] = records.map { rec in
            orderedColumns.map { key in
                guard let val = rec[key] else { return .null }
                return cellValue(fromJSONValue: val)
            }
        }
        let inferred = inferTypes(columnCount: orderedColumns.count, rows: rows)
        return ParsedImportDataset(columns: orderedColumns, rows: rows, inferredTypes: inferred)
    }

    public static func buildInsertStatements(
        table: String,
        schema: String? = nil,
        targetColumns: [String],
        rows: [[CellValue]],
        dialect: any SQLDialect,
        batchSize: Int = 100
    ) throws -> [String] {
        guard !targetColumns.isEmpty else {
            throw DatabaseError.invalidConfiguration("At least one target column must be mapped.")
        }
        guard !rows.isEmpty else { return [] }
        let qualified = dialect.qualifiedTableName(table: table, schema: schema)
        let colList = targetColumns.map { dialect.quoteIdentifier($0) }.joined(separator: ", ")
        let chunk = max(1, min(batchSize, 500))

        var statements: [String] = []
        var offset = 0
        while offset < rows.count {
            let slice = rows[offset..<min(rows.count, offset + chunk)]
            let tuples = slice.map { row in
                let values = (0..<targetColumns.count).map { idx in
                    let val = idx < row.count ? row[idx] : .null
                    return dialect.formatLiteral(val)
                }.joined(separator: ", ")
                return "(\(values))"
            }.joined(separator: ",\n    ")
            statements.append("INSERT INTO \(qualified) (\(colList))\nVALUES\n    \(tuples);")
            offset += chunk
        }
        return statements
    }

    private static func cellValue(fromJSONValue value: Any) -> CellValue {
        if value is NSNull { return .null }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .boolean(num.boolValue)
            }
            let doubleVal = num.doubleValue
            if floor(doubleVal) == doubleVal, doubleVal >= Double(Int64.min), doubleVal <= Double(Int64.max), !String(describing: value).contains(".") {
                return .integer(num.int64Value)
            }
            return .real(doubleVal)
        }
        if let str = value as? String {
            return .text(str)
        }
        if let jsonData = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            return .text(jsonStr)
        }
        return .text(String(describing: value))
    }

    private static func inferTypes(columnCount: Int, rows: [[CellValue]]) -> [String] {
        var types: [String] = []
        for col in 0..<columnCount {
            var sawInt = false
            var sawReal = false
            var sawBool = false
            var sawText = false

            for row in rows.prefix(500) where col < row.count {
                let val = row[col]
                switch val {
                case .null:
                    break
                case .integer:
                    sawInt = true
                case .real:
                    sawReal = true
                case .boolean:
                    sawBool = true
                case .text(let s):
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { break }
                    if Int64(t) != nil {
                        sawInt = true
                    } else if Double(t) != nil {
                        sawReal = true
                    } else if ["true", "false"].contains(t.lowercased()) {
                        sawBool = true
                    } else {
                        sawText = true
                    }
                case .blob:
                    sawText = true
                }
            }

            if sawText {
                types.append("TEXT")
            } else if sawReal {
                types.append("DOUBLE")
            } else if sawInt {
                types.append("INTEGER")
            } else if sawBool {
                types.append("BOOLEAN")
            } else {
                types.append("TEXT")
            }
        }
        return types
    }

    private static func coerceRows(_ rows: [[CellValue]], inferredTypes: [String]) -> [[CellValue]] {
        rows.map { row in
            row.enumerated().map { idx, val in
                guard idx < inferredTypes.count, case .text(let s) = val else { return val }
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                switch inferredTypes[idx] {
                case "INTEGER":
                    return Int64(trimmed).map(CellValue.integer) ?? val
                case "DOUBLE":
                    return Double(trimmed).map(CellValue.real) ?? val
                case "BOOLEAN":
                    if trimmed.lowercased() == "true" { return .boolean(true) }
                    if trimmed.lowercased() == "false" { return .boolean(false) }
                    return val
                default:
                    return val
                }
            }
        }
    }
}
