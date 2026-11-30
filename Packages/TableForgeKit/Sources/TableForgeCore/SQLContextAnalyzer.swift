import Foundation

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
    private static let reservedWords: Set<String> = [
        "WHERE", "ON", "SET", "GROUP", "ORDER", "LIMIT", "OFFSET", "HAVING",
        "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS", "UNION",
        "VALUES", "AND", "OR", "AS", "SELECT", "FROM", "INTO"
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

        if let regex = try? NSRegularExpression(pattern: "([A-Za-z_][A-Za-z0-9_]*)\\.([A-Za-z0-9_]*)$"),
           let match = regex.firstMatch(in: beforeCursor, range: NSRange(location: 0, length: (beforeCursor as NSString).length)) {
            let nsBefore = beforeCursor as NSString
            activeAlias = nsBefore.substring(with: match.range(at: 1))
            prefix = nsBefore.substring(with: match.range(at: 2))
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

    public static func autocompleteSuggestions(
        sql: String,
        utf16CursorOffset: Int,
        partialWord: String,
        columnsByTable: [String: [ColumnMetadata]],
        fallbackIdentifiers: [String],
        keywords: [String]
    ) -> [String] {
        let context = analyze(sql: sql, utf16CursorOffset: utf16CursorOffset)
        let normalizedColumnsByLowerTable = Dictionary(
            columnsByTable.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )

        if let alias = context.activeAliasBeforeDot {
            let aliasLower = alias.lowercased()
            let targetTable = context.tableAliases[aliasLower] ?? alias
            let prefixLower = context.columnPrefix.lowercased()
            if let cols = normalizedColumnsByLowerTable[targetTable.lowercased()] {
                let names = cols.map(\.name)
                if prefixLower.isEmpty { return names }
                return names.filter { $0.lowercased().hasPrefix(prefixLower) }
            }
        }

        let lowerPartial = partialWord.lowercased()
        guard !lowerPartial.isEmpty else { return [] }

        // Prioritize columns from tables referenced in the current query, then all identifiers, then keywords.
        var prioritizedCols: [String] = []
        for tbl in context.referencedTables {
            if let cols = normalizedColumnsByLowerTable[tbl.lowercased()] {
                prioritizedCols.append(contentsOf: cols.map(\.name))
            }
        }
        let contextualMatches = prioritizedCols.filter { $0.lowercased().hasPrefix(lowerPartial) }
        let identifierMatches = fallbackIdentifiers.filter { $0.lowercased().hasPrefix(lowerPartial) }
        let keywordMatches = keywords.filter { $0.lowercased().hasPrefix(lowerPartial) }

        return Array(NSOrderedSet(array: contextualMatches + identifierMatches + keywordMatches)) as? [String] ?? []
    }
}
