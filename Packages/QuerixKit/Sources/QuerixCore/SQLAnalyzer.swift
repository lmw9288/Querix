import Foundation

public enum SQLSafetyRisk: Sendable, Equatable, Codable {
    case safe
    case mutating(verb: String)
    case writeInsideReadOnlyForm(verb: String)
    case dangerousWithoutWhere(verb: String)
    case destructiveDDL(verb: String)

    public var requiresConfirmation: Bool {
        switch self {
        case .writeInsideReadOnlyForm, .dangerousWithoutWhere, .destructiveDDL:
            return true
        case .safe, .mutating:
            return false
        }
    }

    public var isMutating: Bool {
        switch self {
        case .safe:
            return false
        case .mutating, .writeInsideReadOnlyForm, .dangerousWithoutWhere, .destructiveDDL:
            return true
        }
    }

    public var warningMessage: String? {
        switch self {
        case .safe, .mutating:
            return nil
        case .writeInsideReadOnlyForm(let verb):
            return "A write operation (\(verb)) is embedded in a read-style SQL statement. Review it before continuing."
        case .dangerousWithoutWhere(let verb):
            return "\(verb) statement has no WHERE clause and will affect every row in the table."
        case .destructiveDDL(let verb):
            return "\(verb) statement permanently alters or removes database objects."
        }
    }
}

public enum SQLStatementSplitter {
    /// Splits a multi-statement SQL script on top-level semicolons while ignoring string literals, quoted identifiers, and comments.
    public static func split(_ sql: String) -> [String] {
        var statements: [String] = []
        var current = ""

        enum State {
            case normal
            case singleQuote
            case doubleQuote
            case backtick
            case lineComment
            case blockComment
        }

        var state: State = .normal
        let chars = Array(sql)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            switch state {
            case .normal:
                if c == "-" && next == "-" {
                    state = .lineComment
                    current.append(c)
                    current.append(next!)
                    i += 2
                    continue
                } else if c == "/" && next == "*" {
                    state = .blockComment
                    current.append(c)
                    current.append(next!)
                    i += 2
                    continue
                } else if c == "'" {
                    state = .singleQuote
                    current.append(c)
                } else if c == "\"" {
                    state = .doubleQuote
                    current.append(c)
                } else if c == "`" {
                    state = .backtick
                    current.append(c)
                } else if c == ";" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        statements.append(trimmed)
                    }
                    current = ""
                } else {
                    current.append(c)
                }

            case .singleQuote:
                current.append(c)
                if c == "'" {
                    if next == "'" {
                        current.append(next!)
                        i += 2
                        continue
                    } else {
                        state = .normal
                    }
                }

            case .doubleQuote:
                current.append(c)
                if c == "\"" {
                    if next == "\"" {
                        current.append(next!)
                        i += 2
                        continue
                    } else {
                        state = .normal
                    }
                }

            case .backtick:
                current.append(c)
                if c == "`" {
                    state = .normal
                }

            case .lineComment:
                current.append(c)
                if c == "\n" || c == "\r" {
                    state = .normal
                }

            case .blockComment:
                current.append(c)
                if c == "*" && next == "/" {
                    current.append(next!)
                    state = .normal
                    i += 2
                    continue
                }
            }

            i += 1
        }

        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            statements.append(trailing)
        }
        return statements
    }
}

public enum SQLSafetyAnalyzer {
    private static let readOnlyVerbs: Set<String> = [
        "SELECT", "EXPLAIN", "PRAGMA", "SHOW", "DESCRIBE", "DESC", "VALUES"
    ]

    private static let writeVerbsInsideReadOnlyForms: Set<String> = [
        "INSERT", "UPDATE", "DELETE", "MERGE", "REPLACE", "CREATE", "ALTER", "DROP", "TRUNCATE"
    ]

    private static let destructiveDDLVerbs: Set<String> = [
        "DROP", "TRUNCATE"
    ]

    public static func analyze(_ statement: String) -> SQLSafetyRisk {
        let statements = SQLStatementSplitter.split(statement)
        if statements.count > 1 {
            return highestRisk(in: statements)
        }

        let singleStatement = statements.first ?? statement
        let stripped = stripCommentsAndLiterals(singleStatement)
        let tokens = tokenizeUppercased(stripped)
        guard let firstVerb = tokens.first else {
            return .safe
        }

        if firstVerb == "WITH" {
            if let writeVerb = tokens.dropFirst().first(where: writeVerbsInsideReadOnlyForms.contains) {
                return .writeInsideReadOnlyForm(verb: writeVerb)
            }
            return .safe
        }

        if firstVerb == "SELECT", tokens.contains("INTO") {
            // SELECT INTO creates a table in PostgreSQL and can write files in MySQL.
            return .writeInsideReadOnlyForm(verb: "SELECT INTO")
        }

        if firstVerb == "SELECT",
           let forIndex = tokens.firstIndex(of: "FOR"),
           let lockVerb = tokens.dropFirst(forIndex + 1).first,
           ["UPDATE", "SHARE", "NO", "KEY"].contains(lockVerb) {
            return .writeInsideReadOnlyForm(verb: "SELECT FOR UPDATE/SHARE")
        }

        if firstVerb == "EXPLAIN", tokens.contains("ANALYZE"),
           let writeVerb = tokens.dropFirst().first(where: writeVerbsInsideReadOnlyForms.contains) {
            return .writeInsideReadOnlyForm(verb: "EXPLAIN ANALYZE \(writeVerb)")
        }

        if firstVerb == "PRAGMA" {
            // PRAGMA name = value is mutating; PRAGMA table_info(...) is read-only.
            return stripped.contains("=") ? .mutating(verb: "PRAGMA") : .safe
        }

        if readOnlyVerbs.contains(firstVerb) {
            return .safe
        }

        if destructiveDDLVerbs.contains(firstVerb) {
            return .destructiveDDL(verb: firstVerb)
        }

        if firstVerb == "DELETE" || firstVerb == "UPDATE" {
            if !tokens.contains("WHERE") {
                return .dangerousWithoutWhere(verb: firstVerb)
            }
            return .mutating(verb: firstVerb)
        }

        return .mutating(verb: firstVerb)
    }

    public static func highestRisk(in statements: [String]) -> SQLSafetyRisk {
        var worst: SQLSafetyRisk = .safe
        for stmt in statements {
            let risk = analyze(stmt)
            switch (worst, risk) {
            case (_, .destructiveDDL):
                return risk
            case (.destructiveDDL, _):
                continue
            case (_, .dangerousWithoutWhere):
                worst = risk
            case (.dangerousWithoutWhere, _):
                continue
            case (_, .writeInsideReadOnlyForm):
                worst = risk
            case (.writeInsideReadOnlyForm, _):
                continue
            case (.safe, .mutating):
                worst = risk
            default:
                continue
            }
        }
        return worst
    }

    public static func requiresStrictConfirmation(in statements: [String], environment: ConnectionEnvironment) -> Bool {
        guard environment == .production else { return false }
        let risk = highestRisk(in: statements)
        return risk.requiresConfirmation
    }

    /// Attempts to derive a `SELECT COUNT(*)` SQL statement to estimate affected rows before running UPDATE/DELETE.
    public static func buildImpactCountSQL(for statement: String) -> String? {
        let stripped = stripCommentsAndLiteralsPreserveIdentifiers(statement).trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = stripped.uppercased()

        if upper.hasPrefix("DELETE ") {
            if let fromRange = upper.range(of: "\\bFROM\\b", options: .regularExpression) {
                let tail = String(stripped[fromRange.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
                return "SELECT COUNT(*) AS estimated_affected_rows \(tail);"
            }
        } else if upper.hasPrefix("UPDATE ") {
            guard let setRange = upper.range(of: "\\bSET\\b", options: .regularExpression) else { return nil }
            let afterUpdate = String(stripped[stripped.index(stripped.startIndex, offsetBy: 6)..<setRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !afterUpdate.isEmpty else { return nil }
            if let whereRange = upper.range(of: "\\bWHERE\\b", options: .regularExpression) {
                let whereClause = String(stripped[whereRange.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
                return "SELECT COUNT(*) AS estimated_affected_rows FROM \(afterUpdate) \(whereClause);"
            }
            return "SELECT COUNT(*) AS estimated_affected_rows FROM \(afterUpdate);"
        }
        return nil
    }

    /// Best-effort extraction of single target table for inline editing of SELECT result sets.
    public static func extractSingleSelectTargetTable(from statement: String) -> String? {
        let trimmed = statement.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("SELECT ") else { return nil }
        let disallowed = [" JOIN ", " UNION ", " INTERSECT ", " EXCEPT ", " GROUP BY ", " HAVING ", " DISTINCT "]
        for kw in disallowed where upper.contains(kw) {
            return nil
        }
        guard let fromRange = trimmed.range(of: "\\bFROM\\b", options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let afterFrom = String(trimmed[fromRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !afterFrom.hasPrefix("(") else { return nil }
        let stopTokens = [" WHERE ", " ORDER BY ", " LIMIT ", " OFFSET ", " FOR ", " LOCK ", ";"]
        var tableClause = afterFrom
        for tok in stopTokens {
            if let r = tableClause.range(of: tok, options: .caseInsensitive) {
                tableClause = String(tableClause[..<r.lowerBound])
            }
        }
        let cleaned = tableClause.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.contains(",") else { return nil }
        // Handle optional alias and schema qualifier (`schema.table alias`)
        let firstPart = cleaned.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        let unquoted = firstPart
            .split(separator: ".")
            .last
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"`[]")) }
        return (unquoted?.isEmpty == false) ? unquoted : nil
    }

    private static func stripCommentsAndLiteralsPreserveIdentifiers(_ sql: String) -> String {
        var output = ""
        let chars = Array(sql)
        var i = 0
        enum State { case normal, singleQuote, lineComment, blockComment }
        var state: State = .normal
        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
            switch state {
            case .normal:
                if c == "-" && next == "-" { state = .lineComment; i += 2; continue }
                else if c == "/" && next == "*" { state = .blockComment; i += 2; continue }
                else if c == "'" { state = .singleQuote; output.append(c) }
                else { output.append(c) }
            case .singleQuote:
                output.append(c)
                if c == "'" {
                    if next == "'" { output.append("'"); i += 2; continue }
                    state = .normal
                }
            case .lineComment:
                if c == "\n" || c == "\r" { state = .normal; output.append(" ") }
            case .blockComment:
                if c == "*" && next == "/" { state = .normal; output.append(" "); i += 2; continue }
            }
            i += 1
        }
        return output
    }

    private static func stripCommentsAndLiterals(_ sql: String) -> String {
        var output = ""
        let chars = Array(sql)
        var i = 0

        enum State {
            case normal, singleQuote, doubleQuote, backtick, lineComment, blockComment
        }
        var state: State = .normal

        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            switch state {
            case .normal:
                if c == "-" && next == "-" {
                    state = .lineComment
                    i += 2
                    continue
                } else if c == "/" && next == "*" {
                    state = .blockComment
                    i += 2
                    continue
                } else if c == "'" {
                    state = .singleQuote
                    output.append(" ")
                } else if c == "\"" {
                    state = .doubleQuote
                    output.append(" ")
                } else if c == "`" {
                    state = .backtick
                    output.append(" ")
                } else {
                    output.append(c)
                }

            case .singleQuote:
                if c == "'" {
                    if next == "'" {
                        i += 2
                        continue
                    }
                    state = .normal
                }

            case .doubleQuote:
                if c == "\"" {
                    if next == "\"" {
                        i += 2
                        continue
                    }
                    state = .normal
                }

            case .backtick:
                if c == "`" {
                    state = .normal
                }

            case .lineComment:
                if c == "\n" || c == "\r" {
                    state = .normal
                    output.append(" ")
                }

            case .blockComment:
                if c == "*" && next == "/" {
                    state = .normal
                    output.append(" ")
                    i += 2
                    continue
                }
            }
            i += 1
        }

        return output
    }

    private static func tokenizeUppercased(_ text: String) -> [String] {
        text.uppercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted)
            .filter { !$0.isEmpty }
    }
}
