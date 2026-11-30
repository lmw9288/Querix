import Foundation

public struct SQLParameterDescriptor: Identifiable, Hashable, Sendable {
    public enum Style: String, Sendable, Hashable {
        case colon      // :user_id
        case mustache   // {{user_id}}
        case positional // $1
    }

    public var id: String { rawToken }
    public let name: String
    public let rawToken: String
    public let style: Style

    public init(name: String, rawToken: String, style: Style) {
        self.name = name
        self.rawToken = rawToken
        self.style = style
    }
}

public enum SQLParameterEngine {
    /// Extracts bind parameters (`:name`, `{{name}}`, `$1`) outside quotes, comments, and `::cast` operators.
    public static func extractParameters(from sql: String) -> [SQLParameterDescriptor] {
        var found: [SQLParameterDescriptor] = []
        var seen: Set<String> = []

        enum State {
            case normal, singleQuote, doubleQuote, backtick, lineComment, blockComment
        }
        var state: State = .normal
        let chars = Array(sql)
        var i = 0

        func appendParam(name: String, raw: String, style: SQLParameterDescriptor.Style) {
            if seen.insert(raw).inserted {
                found.append(SQLParameterDescriptor(name: name, rawToken: raw, style: style))
            }
        }

        while i < chars.count {
            let c = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            switch state {
            case .normal:
                if c == "-" && next == "-" {
                    state = .lineComment; i += 2; continue
                } else if c == "/" && next == "*" {
                    state = .blockComment; i += 2; continue
                } else if c == "'" {
                    state = .singleQuote
                } else if c == "\"" {
                    state = .doubleQuote
                } else if c == "`" {
                    state = .backtick
                } else if c == "{" && next == "{" {
                    var j = i + 2
                    var name = ""
                    var closed = false
                    while j < chars.count {
                        if chars[j] == "}" && j + 1 < chars.count && chars[j + 1] == "}" {
                            closed = true
                            break
                        }
                        name.append(chars[j])
                        j += 1
                    }
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if closed, !trimmedName.isEmpty {
                        let raw = String(chars[i...(j + 1)])
                        appendParam(name: trimmedName, raw: raw, style: .mustache)
                        i = j + 2
                        continue
                    }
                } else if c == ":" && prev != ":" && next != ":" {
                    if let next, next.isLetter || next == "_" {
                        var j = i + 1
                        var name = ""
                        while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") {
                            name.append(chars[j])
                            j += 1
                        }
                        appendParam(name: name, raw: ":\(name)", style: .colon)
                        i = j
                        continue
                    }
                } else if c == "$" && (prev == nil || !(prev!.isLetter || prev!.isNumber || prev == "_")) {
                    if let next, next.isNumber {
                        var j = i + 1
                        var num = ""
                        while j < chars.count && chars[j].isNumber {
                            num.append(chars[j])
                            j += 1
                        }
                        appendParam(name: "$\(num)", raw: "$\(num)", style: .positional)
                        i = j
                        continue
                    }
                }
            case .singleQuote:
                if c == "'" {
                    if next == "'" { i += 2; continue }
                    state = .normal
                }
            case .doubleQuote:
                if c == "\"" {
                    if next == "\"" { i += 2; continue }
                    state = .normal
                }
            case .backtick:
                if c == "`" { state = .normal }
            case .lineComment:
                if c == "\n" || c == "\r" { state = .normal }
            case .blockComment:
                if c == "*" && next == "/" { state = .normal; i += 2; continue }
            }
            i += 1
        }
        return found
    }

    public static func bind(
        sql: String,
        values: [String: String],
        quoteStrings: Bool = true,
        dialect: (any SQLDialect)? = nil
    ) -> String {
        var output = ""
        enum State {
            case normal, singleQuote, doubleQuote, backtick, lineComment, blockComment
        }
        var state: State = .normal
        let chars = Array(sql)
        var i = 0

        func formattedReplacement(_ rawValue: String) -> String {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased() == "NULL" { return "NULL" }
            if !quoteStrings { return rawValue }
            if let intVal = Int64(trimmed) { return String(intVal) }
            if let dblVal = Double(trimmed), trimmed.contains(".") { return String(dblVal) }
            let lower = trimmed.lowercased()
            if lower == "true" || lower == "false" {
                return dialect?.formatLiteral(.boolean(lower == "true")) ?? lower
            }
            return dialect?.formatLiteral(.text(rawValue)) ?? "'\(rawValue.replacingOccurrences(of: "'", with: "''"))'"
        }

        while i < chars.count {
            let c = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            switch state {
            case .normal:
                if c == "-" && next == "-" {
                    state = .lineComment
                    output.append("--")
                    i += 2
                    continue
                } else if c == "/" && next == "*" {
                    state = .blockComment
                    output.append("/*")
                    i += 2
                    continue
                } else if c == "'" {
                    state = .singleQuote
                    output.append(c)
                } else if c == "\"" {
                    state = .doubleQuote
                    output.append(c)
                } else if c == "`" {
                    state = .backtick
                    output.append(c)
                } else if c == "{" && next == "{" {
                    var j = i + 2
                    var name = ""
                    var closed = false
                    while j < chars.count {
                        if chars[j] == "}" && j + 1 < chars.count && chars[j + 1] == "}" {
                            closed = true
                            break
                        }
                        name.append(chars[j])
                        j += 1
                    }
                    if closed {
                        let rawToken = String(chars[i...(j + 1)])
                        if let val = values[rawToken] ?? values[name.trimmingCharacters(in: .whitespacesAndNewlines)] {
                            output.append(formattedReplacement(val))
                            i = j + 2
                            continue
                        }
                    }
                    output.append(c)
                } else if c == ":" && prev != ":" && next != ":" {
                    if let next, next.isLetter || next == "_" {
                        var j = i + 1
                        var name = ""
                        while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") {
                            name.append(chars[j])
                            j += 1
                        }
                        let rawToken = ":\(name)"
                        if let val = values[rawToken] ?? values[name] {
                            output.append(formattedReplacement(val))
                            i = j
                            continue
                        }
                    }
                    output.append(c)
                } else if c == "$" && (prev == nil || !(prev!.isLetter || prev!.isNumber || prev == "_")) {
                    if let next, next.isNumber {
                        var j = i + 1
                        var num = ""
                        while j < chars.count && chars[j].isNumber {
                            num.append(chars[j])
                            j += 1
                        }
                        let rawToken = "$\(num)"
                        if let val = values[rawToken] {
                            output.append(formattedReplacement(val))
                            i = j
                            continue
                        }
                    }
                    output.append(c)
                } else {
                    output.append(c)
                }
            case .singleQuote:
                output.append(c)
                if c == "'" {
                    if next == "'" { output.append("'"); i += 2; continue }
                    state = .normal
                }
            case .doubleQuote:
                output.append(c)
                if c == "\"" {
                    if next == "\"" { output.append("\""); i += 2; continue }
                    state = .normal
                }
            case .backtick:
                output.append(c)
                if c == "`" { state = .normal }
            case .lineComment:
                output.append(c)
                if c == "\n" || c == "\r" { state = .normal }
            case .blockComment:
                output.append(c)
                if c == "*" && next == "/" {
                    output.append("/")
                    state = .normal
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return output
    }
}
