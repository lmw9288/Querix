import Foundation

public enum StreamingExporter {
    /// Streams large tables directly to a file on disk in bounded memory chunks (up to 1,000,000+ rows).
    public static func streamExportTable(
        connection: any DatabaseConnection,
        database: String?,
        tableName: String,
        format: ExportFormat,
        destinationURL: URL,
        chunkSize: Int = 2_000,
        maxRows: Int = 1_000_000,
        progress: (@Sendable (Int, Int64?) -> Void)? = nil
    ) async throws -> Int {
        if format == .xlsx {
            // OOXML spreadsheet requires complete XML structure; keep clean capped export.
            var allRows: [[CellValue]] = []
            var cols: [ColumnMetadata] = []
            var offset = 0
            let xlsxCap = min(maxRows, 100_000)
            while allRows.count < xlsxCap {
                let page = try await connection.fetchTableData(
                    database: database,
                    table: tableName,
                    page: PageRequest(offset: offset, limit: min(chunkSize, xlsxCap - allRows.count)),
                    sort: nil,
                    filter: nil
                )
                if cols.isEmpty { cols = page.columns }
                if page.rows.isEmpty { break }
                allRows.append(contentsOf: page.rows)
                progress?(allRows.count, page.totalRowCount)
                if page.rows.count < chunkSize { break }
                offset += page.rows.count
            }
            let data = ResultExporter.exportXLSX(result: QueryResult(columns: cols, rows: allRows, sourceTable: tableName), sheetName: tableName)
            try data.write(to: destinationURL, options: .atomic)
            return allRows.count
        }

        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var exported = 0
        var offset = 0
        var wroteHeader = false
        var columns: [ColumnMetadata] = []
        var pkCols: [String] = []
        let effectiveChunk = max(100, min(chunkSize, 5_000))

        if format == .json {
            try handle.write(contentsOf: Data("[\n".utf8))
        }

        var firstJSONObject = true

        while exported < maxRows {
            let page = try await connection.fetchTableData(
                database: database,
                table: tableName,
                page: PageRequest(offset: offset, limit: min(effectiveChunk, maxRows - exported)),
                sort: nil,
                filter: nil
            )
            if columns.isEmpty {
                columns = page.columns
                pkCols = page.primaryKeyColumns
            }
            if page.rows.isEmpty { break }

            let chunkResult = QueryResult(
                columns: columns,
                rows: page.rows,
                sourceTable: tableName,
                primaryKeyColumns: pkCols
            )

            switch format {
            case .csv:
                let csvChunk = ResultExporter.exportCSV(result: chunkResult)
                let lines = csvChunk.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let slice = wroteHeader ? Array(lines.dropFirst()) : lines
                wroteHeader = true
                if !slice.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + slice.joined(separator: "\n")
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .markdown:
                let md = ResultExporter.exportMarkdown(result: chunkResult)
                let lines = md.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let slice = wroteHeader ? Array(lines.dropFirst(2)) : lines
                wroteHeader = true
                if !slice.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + slice.joined(separator: "\n")
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .jsonl:
                let jsonl = ResultExporter.exportJSONLines(result: chunkResult)
                if !jsonl.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + jsonl
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .json:
                let jsonl = ResultExporter.exportJSONLines(result: chunkResult)
                for line in jsonl.split(separator: "\n", omittingEmptySubsequences: true) {
                    let prefix = firstJSONObject ? "  " : ",\n  "
                    firstJSONObject = false
                    try handle.write(contentsOf: Data("\(prefix)\(line)".utf8))
                }

            case .sqlInsert:
                let sqlText = ResultExporter.exportSQLInsert(result: chunkResult, tableName: tableName, dialect: connection.dialect)
                if !sqlText.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + sqlText
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .sqlUpdate:
                let sqlText = ResultExporter.exportSQLUpdate(result: chunkResult, tableName: tableName, primaryKeys: pkCols, dialect: connection.dialect)
                if !sqlText.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + sqlText
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .sqlUpsert:
                let sqlText = ResultExporter.exportSQLUpsert(result: chunkResult, tableName: tableName, primaryKeys: pkCols, dialect: connection.dialect, kind: connection.profile.kind)
                if !sqlText.isEmpty {
                    let text = (exported > 0 ? "\n" : "") + sqlText
                    try handle.write(contentsOf: Data(text.utf8))
                }

            case .xlsx:
                break
            }

            exported += page.rows.count
            offset += page.rows.count
            progress?(exported, page.totalRowCount)
            if page.rows.count < effectiveChunk { break }
        }

        if format == .json {
            try handle.write(contentsOf: Data("\n]\n".utf8))
        }

        return exported
    }
}
