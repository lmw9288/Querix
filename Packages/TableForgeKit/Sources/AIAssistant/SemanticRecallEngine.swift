import Foundation
import TableForgeCore

public enum SemanticRecallEngine {
    /// Extracts tokens supporting both ASCII words and Chinese bigrams/substrings for relevance scoring.
    private static func tokenize(_ text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []

        // ASCII words >= 2 chars
        let asciiWords = lower.split(whereSeparator: { !$0.isASCII || (!$0.isLetter && !$0.isNumber && $0 != "_") })
        for w in asciiWords where w.count >= 2 {
            tokens.append(String(w))
        }

        // Non-ASCII character sequences -> 2-char shingles for CJK matching
        var nonASCII = ""
        for ch in lower {
            if !ch.isASCII && ch.isLetter {
                nonASCII.append(ch)
            } else {
                if nonASCII.count >= 2 {
                    let chars = Array(nonASCII)
                    for i in 0..<(chars.count - 1) {
                        tokens.append(String(chars[i]) + String(chars[i + 1]))
                    }
                }
                nonASCII.removeAll(keepingCapacity: true)
            }
        }
        if nonASCII.count >= 2 {
            let chars = Array(nonASCII)
            for i in 0..<(chars.count - 1) {
                tokens.append(String(chars[i]) + String(chars[i + 1]))
            }
        }
        return tokens
    }

    public static func buildSemanticContextBlock(
        question: String,
        glossary: [SemanticGlossaryEntry],
        savedQueries: [SavedQuery],
        connectionID: UUID?,
        maxGlossaryItems: Int = 8,
        maxFewShotItems: Int = 4
    ) -> String {
        let qTokens = Set(tokenize(question))

        let scopedGlossary = glossary.filter { $0.connectionID == nil || $0.connectionID == connectionID }
        let rankedGlossary: [SemanticGlossaryEntry] = scopedGlossary
            .map { entry -> (SemanticGlossaryEntry, Int) in
                let hay = "\(entry.term) \(entry.definition) \(entry.sqlHint)".lowercased()
                let hits = qTokens.reduce(0) { $0 + (hay.contains($1) ? 1 : 0) }
                // Include high-value connection-specific definitions even on 0 overlap (up to a few)
                let bonus = (entry.connectionID == connectionID ? 1 : 0)
                return (entry, hits * 10 + bonus)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(maxGlossaryItems)
            .map(\.0)

        let scopedSaved = savedQueries.filter { $0.connectionID == nil || $0.connectionID == connectionID }
        let rankedExamples: [SavedQuery] = scopedSaved
            .map { q -> (SavedQuery, Int) in
                let hay = "\(q.name) \(q.folder ?? "") \(q.sql)".lowercased()
                let hits = qTokens.reduce(0) { $0 + (hay.contains($1) ? 1 : 0) }
                return (q, hits)
            }
            .filter { $0.1 > 0 || scopedSaved.count <= maxFewShotItems }
            .sorted { $0.1 > $1.1 }
            .prefix(maxFewShotItems)
            .map(\.0)

        var sections: [String] = []
        if !rankedGlossary.isEmpty {
            let rows = rankedGlossary.map { entry in
                let hint = entry.sqlHint.trimmingCharacters(in: .whitespacesAndNewlines)
                if hint.isEmpty {
                    return "- \(entry.term): \(entry.definition)"
                }
                return "- \(entry.term): \(entry.definition) | SQL Hint: `\(hint)`"
            }.joined(separator: "\n")
            sections.append("Business Semantic Glossary (authoritative definitions):\n\(rows)")
        }

        if !rankedExamples.isEmpty {
            let examples = rankedExamples.map { item in
                let clippedSQL = item.sql.trimmingCharacters(in: .whitespacesAndNewlines)
                return "-- Reference: \(item.name)\n\(clippedSQL)"
            }.joined(separator: "\n\n")
            sections.append("Saved Reference SQL Examples (Few-Shot):\n```sql\n\(examples)\n```")
        }

        return sections.joined(separator: "\n\n")
    }
}
