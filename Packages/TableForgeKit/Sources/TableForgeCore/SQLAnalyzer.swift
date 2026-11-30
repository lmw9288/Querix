import Foundation

public enum SQLSafetyRisk: Sendable, Equatable, Codable {
    case safe
    case mutating(verb: String)
    case dangerousWithoutWhere(verb: String)
    case destructiveDDL(verb: String)

    public var requiresConfirmation: Bool {
        switch self {
        case .dangerousWithoutWhere, .destructiveDDL:
            return true
        case .safe, .mutating:
            return false
        }
    }

    public var isMutating: Bool {
        switch self {
        case .safe:
            return false
        case .mutating, .dangerousWithoutWhere, .destructiveDDL:
            return true
        }
    }

    public var warningMessage: String? {
        switch self {
        case .safe, .mutating:
            return nil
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
        "SELECT", "WITH", "EXPLAIN", "PRAGMA", "SHOW", "DESCRIBE", "DESC", "VALUES"
    ]

    private static let destructiveDDLVerbs: Set<String> = [
        "DROP", "TRUNCATE"
    ]

    public static func analyze(_ statement: String) -> SQLSafetyRisk {
        let stripped = stripCommentsAndLiterals(statement)
        let tokens = tokenizeUppercased(stripped)
        guard let firstVerb = tokens.first else {
            return .safe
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
            case (.safe, .mutating):
                worst = risk
            default:
                continue
            }
        }
        return worst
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
