import Foundation

public struct FederatedTableReference: Identifiable, Sendable, Hashable {
    public var id: String { "\(rawToken)->\(localAlias)" }
    public let rawToken: String
    public let connectionName: String
    public let databaseName: String?
    public let tableName: String
    public let localAlias: String

    public init(
        rawToken: String,
        connectionName: String,
        databaseName: String? = nil,
        tableName: String,
        localAlias: String
    ) {
        self.rawToken = rawToken
        self.connectionName = connectionName
        self.databaseName = databaseName
        self.tableName = tableName
        self.localAlias = localAlias
    }
}

public struct FederatedRewriteResult: Sendable {
    public let rewrittenSQL: String
    public let references: [FederatedTableReference]

    public var isFederated: Bool { !references.isEmpty }
}

public enum FederatedQueryParser {
    /// Detects `@connection.table` or `@connection.db.table` references outside string literals and comments,
    /// and rewrites each unique reference to a clean local staging table name `_fed_0`, `_fed_1`, ...
    public static func rewrite(sql: String) -> FederatedRewriteResult {
        // Supports `@conn.table`, `@"My Conn".table`, `@conn.db.table`.
        let pattern = #"@(?:"([^"]+)"|([A-Za-z_][A-Za-z0-9_-]*))(?:\.([A-Za-z_][A-Za-z0-9_]*))?\.([A-Za-z_][A-Za-z0-9_]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return FederatedRewriteResult(rewrittenSQL: sql, references: [])
        }
        let ns = sql as NSString
        let matches = regex.matches(in: sql, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return FederatedRewriteResult(rewrittenSQL: sql, references: [])
        }

        var refsByKey: [String: FederatedTableReference] = [:]
        var orderedRefs: [FederatedTableReference] = []
        var rewritten = sql as NSString

        // Collect first in forward order so aliases are deterministic `_fed_0`, `_fed_1`
        struct Replacement {
            let range: NSRange
            let alias: String
        }
        var replacements: [Replacement] = []

        for m in matches {
            if SQLContextAnalyzer.isInsideCommentOrString(sql: sql, utf16CursorOffset: m.range.location) {
                continue
            }
            let rawToken = ns.substring(with: m.range)
            let connName: String
            if m.range(at: 1).location != NSNotFound {
                connName = ns.substring(with: m.range(at: 1))
            } else if m.range(at: 2).location != NSNotFound {
                connName = ns.substring(with: m.range(at: 2))
            } else {
                continue
            }
            let dbName: String? = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil
            let tableName = ns.substring(with: m.range(at: 4))
            let dedupKey = "\(connName.lowercased()):\(dbName?.lowercased() ?? ""):\(tableName.lowercased())"

            let localAlias: String
            if let existing = refsByKey[dedupKey] {
                localAlias = existing.localAlias
            } else {
                localAlias = "_fed_\(orderedRefs.count)"
                let ref = FederatedTableReference(
                    rawToken: rawToken,
                    connectionName: connName,
                    databaseName: dbName,
                    tableName: tableName,
                    localAlias: localAlias
                )
                refsByKey[dedupKey] = ref
                orderedRefs.append(ref)
            }
            replacements.append(Replacement(range: m.range, alias: localAlias))
        }

        for rep in replacements.reversed() {
            rewritten = rewritten.replacingCharacters(in: rep.range, with: rep.alias) as NSString
        }

        return FederatedRewriteResult(rewrittenSQL: rewritten as String, references: orderedRefs)
    }
}
