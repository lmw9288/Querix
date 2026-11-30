import Foundation

public enum SQLFormatter {
    private static let majorClauses: Set<String> = [
        "WITH", "SELECT", "FROM", "WHERE",
        "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "FULL JOIN", "CROSS JOIN", "OUTER JOIN", "JOIN",
        "ON", "GROUP BY", "HAVING", "ORDER BY", "LIMIT", "OFFSET",
        "UNION ALL", "UNION", "INTERSECT", "EXCEPT",
        "INSERT INTO", "VALUES", "UPDATE", "SET", "DELETE FROM", "RETURNING"
    ]

    private static let keywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
        "CREATE", "TABLE", "INDEX", "VIEW", "TRIGGER", "FUNCTION", "PROCEDURE", "DROP", "ALTER", "ADD", "COLUMN", "RENAME", "TO",
        "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS", "ON", "GROUP", "BY", "ORDER", "ASC", "DESC",
        "HAVING", "LIMIT", "OFFSET", "AS", "AND", "OR", "NOT", "NULL", "IS", "IN", "EXISTS", "BETWEEN", "LIKE", "ILIKE",
        "DISTINCT", "COUNT", "SUM", "AVG", "MIN", "MAX", "COALESCE", "CAST",
        "BEGIN", "COMMIT", "ROLLBACK", "TRANSACTION", "PRIMARY", "KEY", "REFERENCES", "FOREIGN", "CONSTRAINT",
        "EXPLAIN", "QUERY", "PLAN", "PRAGMA", "WITH", "RECURSIVE", "UNION", "INTERSECT", "EXCEPT", "ALL",
        "CASE", "WHEN", "THEN", "ELSE", "END", "SHOW", "TABLES", "DATABASES", "DESCRIBE", "RETURNING"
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

    /// Returns the trimmed UTF-16 NSRange of the SQL statement under the cursor, useful for editor highlighting.
    public static func statementRangeAtCursor(in sql: String, utf16Offset: Int) -> NSRange? {
        let statements = splitWithRanges(sql)
        guard !statements.isEmpty else { return nil }
        let chosen: (text: String, range: NSRange)? = statements.first(where: {
            utf16Offset >= $0.range.location && utf16Offset <= $0.range.location + $0.range.length
        }) ?? statements.last
        guard let item = chosen else { return nil }
        let nsSQL = sql as NSString
        guard item.range.location + item.range.length <= nsSQL.length else { return item.range }
        let raw = nsSQL.substring(with: item.range)
        let leadingWS = raw.utf16.prefix(while: {
            CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar($0) ?? " ")
        }).count
        let trailingWS = raw.utf16.reversed().prefix(while: {
            CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar($0) ?? " ")
        }).count
        let newLoc = item.range.location + leadingWS
        let newLen = max(0, item.range.length - leadingWS - trailingWS)
        return newLen > 0 ? NSRange(location: newLoc, length: newLen) : nil
    }

    public static func format(_ sql: String) -> String {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let parts = SQLStatementSplitter.split(trimmed)
        let formattedStatements = parts.map { formatSingleStatement($0) }
        return formattedStatements.joined(separator: ";\n\n") + (trimmed.hasSuffix(";") ? ";" : "")
    }

    private static func formatSingleStatement(_ statement: String) -> String {
        enum Token {
            case word(String)
            case protected(String)
            case comment(String)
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
                tokens.append(.comment(buf))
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
                tokens.append(.comment(buf))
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
            } else if (c == ":" || c == "$") && next != nil && (next!.isLetter || next!.isNumber || next == "_") {
                var buf = String(c)
                i += 1
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    buf.append(chars[i])
                    i += 1
                }
                tokens.append(.protected(buf))
                continue
            } else if c == "{" && next == "{" {
                var buf = "{{"
                i += 2
                while i < chars.count {
                    buf.append(chars[i])
                    if chars[i] == "}" && (i + 1 < chars.count) && chars[i + 1] == "}" {
                        buf.append("}")
                        i += 2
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
                // Keep multi-character SQL operators intact.
                if let next {
                    let pair = String([c, next])
                    if ["!=", "<>", "<=", ">=", "::", "||", "->>", "->"].contains(pair) {
                        tokens.append(.symbol(pair))
                        i += 2
                        continue
                    }
                }
                tokens.append(.symbol(String(c)))
                i += 1
            }
        }

        var lines: [String] = []
        var currentLine = ""
        var parenDepth = 0

        func flushLine() {
            if !currentLine.isEmpty {
                lines.append(currentLine)
                currentLine = ""
            }
        }

        var idx = 0
        while idx < tokens.count {
            switch tokens[idx] {
            case .comment(let commentText):
                if commentText.hasPrefix("--") {
                    if currentLine.isEmpty {
                        lines.append(commentText)
                    } else {
                        currentLine += " " + commentText
                        flushLine()
                    }
                } else {
                    if currentLine.isEmpty {
                        lines.append(commentText)
                    } else {
                        currentLine += " " + commentText
                    }
                }
                idx += 1
                continue

            case .word(let w1):
                if parenDepth == 0 {
                    let twoWord: String? = {
                        if idx + 1 < tokens.count, case .word(let w2) = tokens[idx + 1] {
                            return "\(w1) \(w2)"
                        }
                        return nil
                    }()
                    if let twoWord, majorClauses.contains(twoWord) {
                        flushLine()
                        currentLine = twoWord.hasSuffix("JOIN") || twoWord == "ON" ? "  \(twoWord)" : twoWord
                        idx += 2
                        continue
                    } else if majorClauses.contains(w1) {
                        flushLine()
                        if w1 == "JOIN" || w1 == "ON" {
                            currentLine = "  \(w1)"
                        } else {
                            currentLine = w1
                        }
                        idx += 1
                        continue
                    } else if (w1 == "AND" || w1 == "OR") && !currentLine.isEmpty {
                        flushLine()
                        currentLine = "  \(w1)"
                        idx += 1
                        continue
                    } else if w1 == "WHEN" || w1 == "ELSE" {
                        flushLine()
                        currentLine = "    \(w1)"
                        idx += 1
                        continue
                    }
                }

            default:
                break
            }

            let text: String
            switch tokens[idx] {
            case .word(let s), .protected(let s), .comment(let s), .symbol(let s):
                text = s
            }

            if text == "(" { parenDepth += 1 }
            if text == ")" { parenDepth = max(0, parenDepth - 1) }

            let noSpaceBefore = [",", ")", ".", "::", "[", "]"].contains(text)
            let noSpaceAfterPrev = currentLine.hasSuffix("(") || currentLine.hasSuffix(".") || currentLine.hasSuffix("::") || currentLine.hasSuffix("[")
            if currentLine.isEmpty {
                currentLine = text
            } else if noSpaceBefore || noSpaceAfterPrev {
                currentLine += text
            } else if text == "(" {
                let lastWord = currentLine.split(separator: " ").last.map(String.init)?.uppercased() ?? ""
                let isFunctionCall = ["COUNT", "SUM", "AVG", "MIN", "MAX", "COALESCE", "CAST", "LOWER", "UPPER", "TRIM", "LENGTH", "DATE", "SUBSTR", "IFNULL"].contains(lastWord)
                currentLine += isFunctionCall ? "(" : " ("
            } else {
                currentLine += " " + text
            }
            idx += 1
        }
        flushLine()
        return lines.joined(separator: "\n")
    }

    private static func splitWithRanges(_ sql: String) -> [(text: String, range: NSRange)] {
        let nsSQL = sql as NSString
        var results: [(String, NSRange)] = []
        var startUTF16 = 0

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
                if c == 45 && next == 45 {
                    state = .lineComment; i += 2; continue
                } else if c == 47 && next == 42 {
                    state = .blockComment; i += 2; continue
                } else if c == 39 {
                    state = .singleQuote
                } else if c == 34 {
                    state = .doubleQuote
                } else if c == 96 {
                    state = .backtick
                } else if c == 59 {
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
        }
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
