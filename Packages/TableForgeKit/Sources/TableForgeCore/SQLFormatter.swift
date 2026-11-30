import Foundation

public enum SQLFormatter {
    private static let majorClauses: [String] = [
        "SELECT", "FROM", "WHERE", "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "OUTER JOIN", "JOIN",
        "GROUP BY", "ORDER BY", "HAVING", "LIMIT", "OFFSET", "UNION ALL", "UNION", "VALUES", "SET"
    ]

    private static let keywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
        "CREATE", "TABLE", "INDEX", "VIEW", "DROP", "ALTER", "ADD", "COLUMN", "RENAME", "TO",
        "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "GROUP", "BY", "ORDER", "ASC", "DESC",
        "HAVING", "LIMIT", "OFFSET", "AS", "AND", "OR", "NOT", "NULL", "IS", "IN", "EXISTS",
        "DISTINCT", "COUNT", "SUM", "AVG", "MIN", "MAX", "BEGIN", "COMMIT", "ROLLBACK",
        "TRANSACTION", "PRIMARY", "KEY", "REFERENCES", "EXPLAIN", "QUERY", "PLAN", "PRAGMA",
        "WITH", "UNION", "ALL", "CASE", "WHEN", "THEN", "ELSE", "END", "SHOW", "TABLES", "DATABASES"
    ]

    /// Extracts the individual statement containing the UTF-16 cursor offset, or nil if empty.
    public static func statementAtCursor(in sql: String, utf16Offset: Int) -> String? {
        let statements = splitWithRanges(sql)
        guard !statements.isEmpty else { return nil }
        for item in statements {
            if utf16Offset >= item.range.location && utf16Offset <= item.range.location + item.range.length {
                return item.text
            }
        }
        return statements.last?.text
    }

    public static func format(_ sql: String) -> String {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let parts = SQLStatementSplitter.split(trimmed)
        let formattedStatements = parts.map { formatSingleStatement($0) }
        return formattedStatements.joined(separator: ";\n\n") + (trimmed.hasSuffix(";") ? ";" : "")
    }

    private static func formatSingleStatement(_ statement: String) -> String {
        // Tokenize preserving string literals, quoted identifiers, and comments verbatim.
        enum Token {
            case word(String)
            case protected(String)
            case symbol(String)
        }

        var tokens: [Token] = []
        let chars = Array(statement)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if c.isWhitespace {
                i += 1
                continue
            } else if c == "-" && next == "-" {
                var buf = ""
                while i < chars.count && chars[i] != "\n" {
                    buf.append(chars[i])
                    i += 1
                }
                tokens.append(.protected(buf))
                continue
            } else if c == "/" && next == "*" {
                var buf = "/*"
                i += 2
                while i < chars.count {
                    buf.append(chars[i])
                    if chars[i] == "*" && (i + 1 < chars.count) && chars[i + 1] == "/" {
                        buf.append("/")
                        i += 2
                        break
                    }
                    i += 1
                }
                tokens.append(.protected(buf))
                continue
            } else if c == "'" || c == "\"" || c == "`" {
                let quote = c
                var buf = String(quote)
                i += 1
                while i < chars.count {
                    buf.append(chars[i])
                    if chars[i] == quote {
                        if i + 1 < chars.count && chars[i + 1] == quote {
                            buf.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                tokens.append(.protected(buf))
                continue
            } else if c.isLetter || c == "_" {
                var buf = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    buf.append(chars[i])
                    i += 1
                }
                let upper = buf.uppercased()
                tokens.append(.word(keywords.contains(upper) ? upper : buf))
                continue
            } else if c.isNumber {
                var buf = ""
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") {
                    buf.append(chars[i])
                    i += 1
                }
                tokens.append(.protected(buf))
                continue
            } else {
                tokens.append(.symbol(String(c)))
                i += 1
            }
        }

        var lines: [String] = []
        var currentLine = ""

        var idx = 0
        while idx < tokens.count {
            if case .word(let w1) = tokens[idx] {
                let twoWord: String? = {
                    if idx + 1 < tokens.count, case .word(let w2) = tokens[idx + 1] {
                        return "\(w1) \(w2)"
                    }
                    return nil
                }()

                if let twoWord, majorClauses.contains(twoWord) {
                    if !currentLine.isEmpty {
                        lines.append(currentLine)
                    }
                    currentLine = twoWord
                    idx += 2
                    continue
                } else if majorClauses.contains(w1) {
                    if !currentLine.isEmpty {
                        lines.append(currentLine)
                    }
                    currentLine = w1
                    idx += 1
                    continue
                }
            }

            let text: String
            switch tokens[idx] {
            case .word(let s), .protected(let s), .symbol(let s):
                text = s
            }

            if currentLine.isEmpty {
                currentLine = text
            } else if text == "," || text == ")" || text == "." || currentLine.hasSuffix("(") || currentLine.hasSuffix(".") {
                currentLine += text
            } else if text == "(" {
                currentLine += " ("
            } else {
                currentLine += " " + text
            }
            idx += 1
        }
        if !currentLine.isEmpty {
            lines.append(currentLine)
        }
        return lines.joined(separator: "\n")
    }

    private static func splitWithRanges(_ sql: String) -> [(text: String, range: NSRange)] {
        let nsSQL = sql as NSString
        var results: [(String, NSRange)] = []
        var startUTF16 = 0
        var currentUTF16 = 0

        enum State {
            case normal, singleQuote, doubleQuote, backtick, lineComment, blockComment
        }
        var state: State = .normal
        let units = Array(sql.utf16)
        var i = 0

        while i < units.count {
            let c = units[i]
            let next: UInt16? = (i + 1 < units.count) ? units[i + 1] : nil
            switch state {
            case .normal:
                if c == 45 && next == 45 { // --
                    state = .lineComment; i += 2; continue
                } else if c == 47 && next == 42 { // /*
                    state = .blockComment; i += 2; continue
                } else if c == 39 { // '
                    state = .singleQuote
                } else if c == 34 { // "
                    state = .doubleQuote
                } else if c == 96 { // `
                    state = .backtick
                } else if c == 59 { // ;
                    let range = NSRange(location: startUTF16, length: i - startUTF16)
                    let text = nsSQL.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        results.append((text, range))
                    }
                    startUTF16 = i + 1
                }
            case .singleQuote:
                if c == 39 {
                    if next == 39 { i += 2; continue }
                    state = .normal
                }
            case .doubleQuote:
                if c == 34 {
                    if next == 34 { i += 2; continue }
                    state = .normal
                }
            case .backtick:
                if c == 96 { state = .normal }
            case .lineComment:
                if c == 10 || c == 13 { state = .normal }
            case .blockComment:
                if c == 42 && next == 47 { state = .normal; i += 2; continue }
            }
            i += 1
            currentUTF16 = i
        }
        _ = currentUTF16
        if startUTF16 < units.count {
            let range = NSRange(location: startUTF16, length: units.count - startUTF16)
            let text = nsSQL.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                results.append((text, range))
            }
        }
        return results
    }
}
