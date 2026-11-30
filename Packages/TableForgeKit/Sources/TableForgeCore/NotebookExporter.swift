import Foundation

public enum NotebookExporter {
    public static func exportMarkdown(
        notebook: SQLNotebookDocument,
        resultsByCellID: [UUID: QueryResult]
    ) -> String {
        var out: [String] = [
            "# \(notebook.title)",
            "_Exported at \(ISO8601DateFormatter().string(from: Date()))_",
            ""
        ]

        for (index, cell) in notebook.cells.enumerated() {
            let heading = cell.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Cell \(index + 1)"
                : cell.title
            out.append("## \(heading)")
            out.append("")
            switch cell.kind {
            case .markdown:
                out.append(cell.content)
                out.append("")
            case .sql:
                out.append("```sql")
                out.append(cell.content)
                out.append("```")
                out.append("")
                if let err = cell.lastError {
                    out.append("> **Error:** \(err)")
                    out.append("")
                } else if let res = resultsByCellID[cell.id], !res.columns.isEmpty {
                    let cols = res.columns.map(\.name)
                    out.append("| " + cols.joined(separator: " | ") + " |")
                    out.append("| " + cols.map { _ in "---" }.joined(separator: " | ") + " |")
                    for row in res.rows.prefix(50) {
                        let cells = row.map { $0.displayText.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
                        out.append("| " + cells.joined(separator: " | ") + " |")
                    }
                    if res.rows.count > 50 {
                        out.append("_... showing first 50 of \(res.rows.count) rows_")
                    }
                    out.append("")
                }
            }
        }
        return out.joined(separator: "\n")
    }

    public static func exportHTML(
        notebook: SQLNotebookDocument,
        resultsByCellID: [UUID: QueryResult]
    ) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }

        var sections: [String] = []
        for (index, cell) in notebook.cells.enumerated() {
            let heading = cell.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Cell \(index + 1)"
                : cell.title
            if cell.kind == .markdown {
                sections.append("""
                <section class="cell md">
                  <h3>\(esc(heading))</h3>
                  <pre class="md-text">\(esc(cell.content))</pre>
                </section>
                """)
            } else {
                var body = "<pre class=\"sql\">\(esc(cell.content))</pre>"
                if let err = cell.lastError {
                    body += "<div class=\"err\">\(esc(err))</div>"
                } else if let res = resultsByCellID[cell.id], !res.columns.isEmpty {
                    let ths = res.columns.map { "<th>\(esc($0.name))</th>" }.joined()
                    let trs = res.rows.prefix(100).map { row in
                        "<tr>" + row.map { "<td>\(esc($0.displayText))</td>" }.joined() + "</tr>"
                    }.joined()
                    body += "<div class=\"meta\">\(res.rows.count) row(s) • \(String(format: "%.1f", res.executionTimeMs)) ms</div>"
                    body += "<div class=\"tbl-wrap\"><table><thead><tr>\(ths)</tr></thead><tbody>\(trs)</tbody></table></div>"
                }
                sections.append("""
                <section class="cell sql-cell">
                  <h3>\(esc(heading))</h3>
                  \(body)
                </section>
                """)
            }
        }

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(esc(notebook.title))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; margin: 32px auto; max-width: 1024px; padding: 0 20px; color: #1d1d1f; background: #fafafa; }
          h1 { margin-bottom: 4px; }
          .subtitle { color: #6e6e73; font-size: 13px; margin-bottom: 24px; }
          .cell { background: #fff; border: 1px solid #e5e5ea; border-radius: 10px; padding: 16px; margin-bottom: 16px; }
          .cell h3 { margin: 0 0 10px 0; font-size: 15px; }
          pre.sql, pre.md-text { background: #f5f5f7; padding: 12px; border-radius: 8px; overflow-x: auto; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
          pre.md-text { font-family: inherit; white-space: pre-wrap; background: transparent; padding: 0; }
          .meta { font-size: 12px; color: #6e6e73; margin: 8px 0; }
          .err { background: #fff2f2; color: #c62828; padding: 10px; border-radius: 6px; font-size: 12px; margin-top: 8px; }
          .tbl-wrap { overflow-x: auto; }
          table { border-collapse: collapse; width: 100%; font-size: 12px; }
          th, td { border: 1px solid #e5e5ea; padding: 6px 8px; text-align: left; }
          th { background: #f5f5f7; font-weight: 600; }
        </style>
        </head>
        <body>
          <h1>\(esc(notebook.title))</h1>
          <div class="subtitle">TableForge SQL Runbook • \(esc(ISO8601DateFormatter().string(from: Date())))</div>
          \(sections.joined(separator: "\n"))
        </body>
        </html>
        """
    }
}
