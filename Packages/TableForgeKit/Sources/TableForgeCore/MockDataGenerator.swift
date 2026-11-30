import Foundation

public enum MockColumnStrategy: Sendable, Hashable {
    case auto
    case skip
    case uuid
    case fullName
    case email
    case phone
    case url
    case integerRange(min: Int64, max: Int64)
    case decimalRange(min: Double, max: Double)
    case boolean
    case recentDate
    case jsonObject
    case enumValues([String])
    case foreignKeySample
    case fixed(String)

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .skip: return "Skip (Auto/Default)"
        case .uuid: return "UUID"
        case .fullName: return "Full Name"
        case .email: return "Email"
        case .phone: return "Phone"
        case .url: return "URL"
        case .integerRange: return "Integer Range"
        case .decimalRange: return "Decimal"
        case .boolean: return "Boolean"
        case .recentDate: return "Timestamp / Date"
        case .jsonObject: return "JSON Object"
        case .enumValues: return "Pick from List"
        case .foreignKeySample: return "Foreign Key Sample"
        case .fixed: return "Fixed Value"
        }
    }
}

public enum MockDataGenerator {
    private static let firstNames = ["Alice", "Bob", "Carol", "David", "Emma", "Frank", "Grace", "Henry", "Iris", "Jack", "Kate", "Leo"]
    private static let lastNames = ["Chen", "Lin", "Wang", "Zhang", "Smith", "Miller", "Davis", "Wilson", "Taylor", "Anderson"]
    private static let domains = ["example.com", "acme.dev", "tableforge.app", "demo.org"]

    public static func inferStrategy(
        for column: ColumnMetadata,
        foreignKeys: [ForeignKeyMetadata] = []
    ) -> MockColumnStrategy {
        let lowerName = column.name.lowercased()
        let upperType = column.declaredType.uppercased()

        if foreignKeys.contains(where: { $0.fromColumn == column.name }) {
            return .foreignKeySample
        }

        if column.isPrimaryKey && (upperType.contains("INT") || upperType.contains("SERIAL")) {
            return .skip
        }
        if let def = column.defaultValue?.lowercased(), def.contains("nextval") || def.contains("autoincrement") {
            return .skip
        }

        if lowerName.contains("uuid") || upperType.contains("UUID") {
            return .uuid
        }
        if lowerName.contains("email") || lowerName.contains("mail") {
            return .email
        }
        if lowerName.contains("phone") || lowerName.contains("mobile") || lowerName.contains("tel") {
            return .phone
        }
        if lowerName.contains("url") || lowerName.contains("website") || lowerName.contains("avatar") {
            return .url
        }
        if lowerName == "name" || lowerName.contains("username") || lowerName.contains("full_name") || lowerName.contains("author") {
            return .fullName
        }
        if lowerName.contains("status") || lowerName.contains("state") || lowerName == "role" || lowerName == "tier" {
            return .enumValues(["active", "pending", "completed", "archived"])
        }
        if upperType.contains("BOOL") || upperType.hasPrefix("TINYINT(1)") || lowerName.hasPrefix("is_") || lowerName.hasPrefix("has_") {
            return .boolean
        }
        if upperType.contains("JSON") {
            return .jsonObject
        }
        if upperType.contains("DATE") || upperType.contains("TIME") || lowerName.hasSuffix("_at") || lowerName.contains("date") {
            return .recentDate
        }
        if upperType.contains("DECIMAL") || upperType.contains("NUMERIC") || upperType.contains("DOUBLE") || upperType.contains("FLOAT") || upperType.contains("REAL") || lowerName.contains("price") || lowerName.contains("amount") {
            return .decimalRange(min: 1.0, max: 999.99)
        }
        if upperType.contains("INT") {
            return .integerRange(min: 1, max: 10_000)
        }
        return .auto
    }

    public static func generateRows(
        structure: TableStructure,
        strategies: [String: MockColumnStrategy],
        count: Int,
        fkSamples: [String: [CellValue]] = [:]
    ) -> (columns: [ColumnMetadata], rows: [[CellValue]]) {
        let activeColumns = structure.columns.filter { col in
            let strategy = strategies[col.name] ?? inferStrategy(for: col, foreignKeys: structure.foreignKeys)
            if case .skip = strategy { return false }
            return true
        }
        guard !activeColumns.isEmpty else { return ([], []) }

        let now = Date()
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var generatedRows: [[CellValue]] = []
        generatedRows.reserveCapacity(max(0, count))

        for rowIndex in 0..<max(0, count) {
            var row: [CellValue] = []
            row.reserveCapacity(activeColumns.count)
            for col in activeColumns {
                let strat = strategies[col.name] ?? inferStrategy(for: col, foreignKeys: structure.foreignKeys)
                let resolved = (strat == .auto) ? inferFallbackAuto(for: col) : strat
                row.append(generateCell(
                    strategy: resolved,
                    column: col,
                    rowIndex: rowIndex,
                    now: now,
                    isoFormatter: isoFormatter,
                    fkPool: fkSamples[col.name] ?? []
                ))
            }
            generatedRows.append(row)
        }

        return (activeColumns, generatedRows)
    }

    public static func generateInsertStatements(
        table: String,
        schema: String? = nil,
        structure: TableStructure,
        strategies: [String: MockColumnStrategy],
        count: Int,
        fkSamples: [String: [CellValue]] = [:],
        dialect: any SQLDialect,
        batchSize: Int = 50
    ) -> [String] {
        let (cols, rows) = generateRows(
            structure: structure,
            strategies: strategies,
            count: count,
            fkSamples: fkSamples
        )
        guard !cols.isEmpty, !rows.isEmpty else { return [] }

        let target = dialect.qualifiedTableName(table: table, schema: schema)
        let colList = cols.map { dialect.quoteIdentifier($0.name) }.joined(separator: ", ")

        var statements: [String] = []
        let chunk = max(1, batchSize)
        var offset = 0
        while offset < rows.count {
            let end = min(rows.count, offset + chunk)
            let tuples = rows[offset..<end].map { row in
                "(" + row.map { dialect.formatLiteral($0) }.joined(separator: ", ") + ")"
            }.joined(separator: ",\n  ")
            statements.append("INSERT INTO \(target) (\(colList))\nVALUES\n  \(tuples);")
            offset = end
        }
        return statements
    }

    private static func inferFallbackAuto(for col: ColumnMetadata) -> MockColumnStrategy {
        let upper = col.declaredType.uppercased()
        if upper.contains("INT") { return .integerRange(min: 1, max: 1000) }
        if upper.contains("REAL") || upper.contains("FLOAT") || upper.contains("DOUBLE") || upper.contains("NUMERIC") || upper.contains("DECIMAL") {
            return .decimalRange(min: 1.0, max: 500.0)
        }
        if upper.contains("BOOL") { return .boolean }
        if upper.contains("DATE") || upper.contains("TIME") { return .recentDate }
        return .fixed("") // handled in generateCell for auto text
    }

    private static func generateCell(
        strategy: MockColumnStrategy,
        column: ColumnMetadata,
        rowIndex: Int,
        now: Date,
        isoFormatter: ISO8601DateFormatter,
        fkPool: [CellValue]
    ) -> CellValue {
        switch strategy {
        case .skip:
            return .null
        case .uuid:
            return .text(UUID().uuidString.lowercased())
        case .fullName:
            let f = firstNames.randomElement() ?? "Alice"
            let l = lastNames.randomElement() ?? "Chen"
            return .text("\(f) \(l)")
        case .email:
            let f = (firstNames.randomElement() ?? "user").lowercased()
            let l = (lastNames.randomElement() ?? "demo").lowercased()
            let d = domains.randomElement() ?? "example.com"
            return .text("\(f).\(l)\(rowIndex + 1)@\(d)")
        case .phone:
            let mid = Int.random(in: 1000...9999)
            let tail = Int.random(in: 1000...9999)
            return .text("138\(mid)\(tail)")
        case .url:
            return .text("https://\(domains.randomElement() ?? "example.com")/item/\(rowIndex + 1)")
        case .integerRange(let minVal, let maxVal):
            let lo = min(minVal, maxVal)
            let hi = max(minVal, maxVal)
            return .integer(Int64.random(in: lo...hi))
        case .decimalRange(let minVal, let maxVal):
            let lo = min(minVal, maxVal)
            let hi = max(minVal, maxVal)
            let v = Double.random(in: lo...hi)
            return .real((v * 100).rounded() / 100)
        case .boolean:
            return .boolean(Bool.random())
        case .recentDate:
            let secondsAgo = Double.random(in: 0...(30 * 24 * 3600))
            let d = now.addingTimeInterval(-secondsAgo)
            let str = isoFormatter.string(from: d).replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: "")
            return .text(str)
        case .jsonObject:
            return .text("{\"index\":\(rowIndex + 1),\"source\":\"mock\"}")
        case .enumValues(let values):
            let pool = values.isEmpty ? ["active", "pending"] : values
            return .text(pool.randomElement() ?? "active")
        case .foreignKeySample:
            if let sampled = fkPool.randomElement() {
                return sampled
            }
            return .integer(Int64(rowIndex + 1))
        case .fixed(let literal):
            if !literal.isEmpty {
                return .text(literal)
            }
            return .text("\(column.name)_\(rowIndex + 1)")
        case .auto:
            return .text("\(column.name)_\(rowIndex + 1)")
        }
    }
}
