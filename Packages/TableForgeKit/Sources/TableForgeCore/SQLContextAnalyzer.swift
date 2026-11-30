import Foundation

public enum SQLCompletionKind: String, Sendable, Hashable {
    case column
    case table
    case keyword
    case function
    case template

    public var badgeLetter: String {
        switch self {
        case .column: return "C"
        case .table: return "T"
        case .keyword: return "K"
        case .function: return "f"
        case .template: return "⌘"
        }
    }
}

public struct SQLCompletionCandidate: Identifiable, Sendable, Hashable {
    public var id: String { "\(kind.rawValue):\(label):\(detail)" }
    public let label: String
    public let insertText: String
    public let kind: SQLCompletionKind
    public let detail: String
    public let score: Int

    public init(
        label: String,
        insertText: String? = nil,
        kind: SQLCompletionKind,
        detail: String = "",
        score: Int = 0
    ) {
        self.label = label
        self.insertText = insertText ?? label
        self.kind = kind
        self.detail = detail
        self.score = score
    }
}

public struct SQLContextAnalysis: Sendable, Hashable {
    public var tableAliases: [String: String]
    public var referencedTables: [String]
    public var activeAliasBeforeDot: String?
    public var columnPrefix: String

    public init(
        tableAliases: [String: String] = [:],
        referencedTables: [String] = [],
        activeAliasBeforeDot: String? = nil,
        columnPrefix: String = ""
    ) {
        self.tableAliases = tableAliases
        self.referencedTables = referencedTables
        self.activeAliasBeforeDot = activeAliasBeforeDot
        self.columnPrefix = columnPrefix
    }
}

public enum SQLContextAnalyzer {
    public enum ClauseExpectation: Sendable, Equatable {
        case qualifiedColumn
        case table
        case columnOrExpression
        case general
    }

    private static let reservedWords: Set<String> = [
        "WHERE", "ON", "SET", "GROUP", "ORDER", "LIMIT", "OFFSET", "HAVING",
        "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS", "UNION",
        "VALUES", "AND", "OR", "AS", "SELECT", "FROM", "INTO"
    ]

    private static let sqlFunctions: Set<String> = [
        "COUNT", "SUM", "AVG", "MIN", "MAX", "COALESCE", "NULLIF", "CAST",
        "LOWER", "UPPER", "TRIM", "SUBSTR", "LENGTH", "NOW", "DATE", "ROUND",
        "ROW_NUMBER", "RANK", "DENSE_RANK", "OVER", "PARTITION", "JSON_EXTRACT"
    ]

    private static let tableTriggerKeywords: Set<String> = [
        "FROM", "JOIN", "UPDATE", "INTO", "TABLE", "DESCRIBE", "DESC", "TRUNCATE"
    ]

    private static let columnTriggerKeywords: Set<String> = [
        "SELECT", "WHERE", "ON", "SET", "AND", "OR", "BY", "HAVING", "DISTINCT", "CASE", "WHEN", "THEN", "ELSE"
    ]

    public static func analyze(sql: String, utf16CursorOffset: Int) -> SQLContextAnalysis {
        let statement = SQLFormatter.statementAtCursor(in: sql, utf16Offset: utf16CursorOffset) ?? sql
        let aliases = extractTableAliases(in: statement)
        let tables = Array(NSOrderedSet(array: aliases.values.map { $0 })) as? [String] ?? []

        let nsText = sql as NSString
        let safeLoc = min(max(0, utf16CursorOffset), nsText.length)
        let beforeCursor = nsText.substring(to: safeLoc)

        var activeAlias: String?
        var prefix = ""

        if let regex = try? NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*\\.)?([A-Za-z_][A-Za-z0-9_]*)\\.([A-Za-z0-9_]*)$"),
           let match = regex.firstMatch(in: beforeCursor, range: NSRange(location: 0, length: (beforeCursor as NSString).length)) {
            let nsBefore = beforeCursor as NSString
            activeAlias = nsBefore.substring(with: match.range(at: 2))
            prefix = nsBefore.substring(with: match.range(at: 3))
        }

        return SQLContextAnalysis(
            tableAliases: aliases,
            referencedTables: tables,
            activeAliasBeforeDot: activeAlias,
            columnPrefix: prefix
        )
    }

    public static func extractTableAliases(in statement: String) -> [String: String] {
        var result: [String: String] = [:]
        // Match FROM/JOIN [schema.]table [AS] [alias]
        let pattern = "\\b(?:FROM|JOIN|UPDATE|INTO)\\s+([`\"A-Za-z0-9_]+(?:\\.[`\"A-Za-z0-9_]+)?)(?:\\s+(?:AS\\s+)?([A-Za-z_][A-Za-z0-9_]*))?"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [:]
        }
        let ns = statement as NSString
        let matches = regex.matches(in: statement, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let rawTable = ns.substring(with: m.range(at: 1))
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "`", with: "")
            let bareTable = rawTable.split(separator: ".").last.map(String.init) ?? rawTable
            result[bareTable.lowercased()] = bareTable

            if m.range(at: 2).location != NSNotFound {
                let candidateAlias = ns.substring(with: m.range(at: 2))
                if !reservedWords.contains(candidateAlias.uppercased()) {
                    result[candidateAlias.lowercased()] = bareTable
                }
            }
        }
        return result
    }

    public static func isInsideCommentOrString(sql: String, utf16CursorOffset: Int) -> Bool {
        let ns = sql as NSString
        let safeLoc = min(max(0, utf16CursorOffset), ns.length)
        var i = 0
        var inSingleQuote = false
        var inDoubleQuote = false
        var inLineComment = false
        var inBlockComment = false

        while i < safeLoc {
            let c = ns.character(at: i)
            let next: unichar = (i + 1 < safeLoc) ? ns.character(at: i + 1) : 0
            if inLineComment {
                if c == 10 { inLineComment = false }
            } else if inBlockComment {
                if c == 42 && next == 47 { // */
                    inBlockComment = false
                    i += 1
                }
            } else if inSingleQuote {
                if c == 39 { // '
                    if next == 39 {
                        i += 1
                    } else {
                        inSingleQuote = false
                    }
                }
            } else if inDoubleQuote {
                if c == 34 { // "
                    inDoubleQuote = false
                }
            } else {
                if c == 45 && next == 45 { // --
                    inLineComment = true
                    i += 1
                } else if c == 47 && next == 42 { // /*
                    inBlockComment = true
                    i += 1
                } else if c == 39 {
                    inSingleQuote = true
                } else if c == 34 {
                    inDoubleQuote = true
                }
            }
            i += 1
        }
        return inSingleQuote || inLineComment || inBlockComment
    }

    public static func detectClauseExpectation(
        sql: String,
        utf16CursorOffset: Int,
        partialWord: String
    ) -> ClauseExpectation {
        let analysis = analyze(sql: sql, utf16CursorOffset: utf16CursorOffset)
        if analysis.activeAliasBeforeDot != nil {
            return .qualifiedColumn
        }

        let nsText = sql as NSString
        let safeLoc = min(max(0, utf16CursorOffset), nsText.length)
        let prefixLen = (partialWord as NSString).length
        let tokenStart = max(0, safeLoc - prefixLen)
        let statement = SQLFormatter.statementAtCursor(in: sql, utf16Offset: safeLoc) ?? nsText.substring(to: tokenStart)
        let rawBefore = nsText.substring(to: tokenStart)
        let upperTrimmed = rawBefore.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        let tokens = rawBefore
            .replacingOccurrences(of: "(", with: " ( ")
            .replacingOccurrences(of: ",", with: " , ")
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.uppercased() }

        if let last = tokens.last {
            if tableTriggerKeywords.contains(last) {
                return .table
            }
            if last == "," {
                // If inside FROM clause without WHERE/SET/SELECT after it, expect table.
                let upperStmt = statement.uppercased()
                if upperStmt.contains(" FROM ") && !upperStmt.contains(" WHERE ") && !upperStmt.contains(" ORDER BY ") && !upperStmt.contains(" GROUP BY ") {
                    if let fromIdx = upperTrimmed.range(of: "\\bFROM\\b", options: .regularExpression, range: nil, locale: nil),
                       upperTrimmed.range(of: "\\bSELECT\\b", options: .regularExpression, range: fromIdx.upperBound..<upperTrimmed.endIndex) == nil {
                        return .table
                    }
                }
                return .columnOrExpression
            }
            if columnTriggerKeywords.contains(last) || last == "(" || last == "=" || last == "<" || last == ">" || last == "!=" {
                return .columnOrExpression
            }
        }
        return .general
    }

    public static func rankedCandidates(
        sql: String,
        utf16CursorOffset: Int,
        partialWord: String,
        columnsByTable: [String: [ColumnMetadata]],
        tableNames: [String] = [],
        fallbackIdentifiers: [String],
        keywords: [String],
        includeTemplates: Bool = true
    ) -> [SQLCompletionCandidate] {
        let context = analyze(sql: sql, utf16CursorOffset: utf16CursorOffset)

        // Build lookup supporting both exact table names and "db.table" bare suffixes.
        var normalizedColumnsByLowerTable: [String: [ColumnMetadata]] = [:]
        for (rawKey, cols) in columnsByTable {
            let lowerKey = rawKey.lowercased()
            normalizedColumnsByLowerTable[lowerKey] = cols
            if let bare = lowerKey.split(separator: ".").last.map(String.init),
               normalizedColumnsByLowerTable[bare] == nil {
                normalizedColumnsByLowerTable[bare] = cols
            }
        }

        if let alias = context.activeAliasBeforeDot {
            let aliasLower = alias.lowercased()
            let targetTable = context.tableAliases[aliasLower] ?? alias
            let prefixLower = context.columnPrefix.lowercased()
            if let cols = normalizedColumnsByLowerTable[targetTable.lowercased()] {
                let filtered = cols.enumerated().compactMap { idx, col -> SQLCompletionCandidate? in
                    let score: Int
                    if prefixLower.isEmpty {
                        score = 1000 - idx
                    } else if col.name.lowercased().hasPrefix(prefixLower) {
                        score = 950 - idx
                    } else if col.name.lowercased().contains(prefixLower) {
                        score = 700 - idx
                    } else {
                        return nil
                    }
                    let pkTag = col.isPrimaryKey ? "PK · " : ""
                    let typeDesc = col.declaredType.isEmpty ? "Column" : col.declaredType
                    return SQLCompletionCandidate(
                        label: col.name,
                        kind: .column,
                        detail: "\(pkTag)\(typeDesc)",
                        score: score
                    )
                }
                return filtered.sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return false
                }
            }
            return []
        }

        let clause = detectClauseExpectation(sql: sql, utf16CursorOffset: utf16CursorOffset, partialWord: partialWord)
        let lowerPartial = partialWord.lowercased()

        // Allow empty partial word only in specific clause triggers (e.g., right after FROM / JOIN / SELECT / WHERE).
        if lowerPartial.isEmpty && clause == .general {
            return []
        }

        var candidatesByKey: [String: SQLCompletionCandidate] = [:]
        func addCandidate(_ candidate: SQLCompletionCandidate) {
            let key = "\(candidate.kind.rawValue):\(candidate.label.lowercased())"
            if let existing = candidatesByKey[key] {
                if candidate.score > existing.score {
                    candidatesByKey[key] = candidate
                }
            } else {
                candidatesByKey[key] = candidate
            }
        }

        func matchScore(name: String, baseScore: Int) -> Int? {
            if lowerPartial.isEmpty {
                return baseScore
            }
            let lowerName = name.lowercased()
            if lowerName == lowerPartial { return baseScore + 120 }
            if lowerName.hasPrefix(lowerPartial) { return baseScore + 80 }
            if lowerName.contains(lowerPartial) { return baseScore - 180 }
            return nil
        }

        // 1. Referenced table columns
        for tbl in context.referencedTables {
            if let cols = normalizedColumnsByLowerTable[tbl.lowercased()] {
                let base = (clause == .columnOrExpression) ? 950 : (clause == .table ? 320 : 800)
                for col in cols {
                    if let s = matchScore(name: col.name, baseScore: base) {
                        let pkTag = col.isPrimaryKey ? "PK · " : ""
                        let typeText = col.declaredType.isEmpty ? tbl : "\(tbl) · \(col.declaredType)"
                        addCandidate(SQLCompletionCandidate(
                            label: col.name,
                            kind: .column,
                            detail: "\(pkTag)\(typeText)",
                            score: s
                        ))
                    }
                }
            }
        }

        // 2. Known tables (from explicit tableNames + columnsByTable keys)
        var tableSet = Set<String>()
        for t in tableNames where !t.isEmpty { tableSet.insert(t) }
        for k in columnsByTable.keys where !k.isEmpty {
            let bare = k.split(separator: ".").last.map(String.init) ?? k
            tableSet.insert(bare)
        }
        let tableBase = (clause == .table) ? 960 : (clause == .general ? 680 : 540)
        for tbl in tableSet {
            if let s = matchScore(name: tbl, baseScore: tableBase) {
                addCandidate(SQLCompletionCandidate(
                    label: tbl,
                    kind: .table,
                    detail: "Table",
                    score: s
                ))
            }
        }

        // 3. Fallback identifiers (columns from unreferenced tables, indexes, views, etc.)
        let identBase = (clause == .table) ? 350 : 500
        for ident in fallbackIdentifiers {
            let isKnownTable = tableSet.contains(ident)
            let kind: SQLCompletionKind = isKnownTable ? .table : .column
            if let s = matchScore(name: ident, baseScore: isKnownTable ? tableBase : identBase) {
                addCandidate(SQLCompletionCandidate(
                    label: ident,
                    kind: kind,
                    detail: isKnownTable ? "Table" : "Column",
                    score: s
                ))
            }
        }

        // 4. SQL Keywords & Functions (skip when only expecting a table right after empty partial)
        if !(clause == .table && lowerPartial.isEmpty) {
            let kwBase = (clause == .general) ? 740 : (clause == .table ? 250 : 620)
            for kw in keywords {
                let isFunc = sqlFunctions.contains(kw.uppercased())
                if let s = matchScore(name: kw, baseScore: isFunc ? kwBase + 15 : kwBase) {
                    addCandidate(SQLCompletionCandidate(
                        label: kw,
                        kind: isFunc ? .function : .keyword,
                        detail: isFunc ? "Function" : "Keyword",
                        score: s
                    ))
                }
            }
        }

        // 5. Live Template abbreviations (when typing at least 1 char)
        if includeTemplates && !lowerPartial.isEmpty && clause != .table {
            for tpl in SQLSmartLimitAndTemplates.templates {
                if let s = matchScore(name: tpl.trigger, baseScore: 760) {
                    addCandidate(SQLCompletionCandidate(
                        label: tpl.trigger,
                        insertText: tpl.template,
                        kind: .template,
                        detail: tpl.title,
                        score: s
                    ))
                }
            }
        }

        return candidatesByKey.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
        .prefix(36)
        .map { $0 }
    }

    public static func autocompleteSuggestions(
        sql: String,
        utf16CursorOffset: Int,
        partialWord: String,
        columnsByTable: [String: [ColumnMetadata]],
        fallbackIdentifiers: [String],
        keywords: [String]
    ) -> [String] {
        let context = analyze(sql: sql, utf16CursorOffset: utf16CursorOffset)
        if context.activeAliasBeforeDot != nil {
            return rankedCandidates(
                sql: sql,
                utf16CursorOffset: utf16CursorOffset,
                partialWord: partialWord,
                columnsByTable: columnsByTable,
                fallbackIdentifiers: fallbackIdentifiers,
                keywords: keywords,
                includeTemplates: false
            ).map(\.label)
        }
        return rankedCandidates(
            sql: sql,
            utf16CursorOffset: utf16CursorOffset,
            partialWord: partialWord,
            columnsByTable: columnsByTable,
            fallbackIdentifiers: fallbackIdentifiers,
            keywords: keywords,
            includeTemplates: false
        ).map(\.label)
    }
}
