import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TableForgeCore

struct SQLNotebookView: View {
    @Environment(AppState.self) private var appState
    let notebookID: UUID

    @State private var notebook: SQLNotebookDocument?
    @State private var resultsByCellID: [UUID: QueryResult] = [:]
    @State private var runningCellIDs: Set<UUID> = []
    @State private var isRunningAll: Bool = false
    @State private var statusBanner: String?

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider()

            if let nb = notebook {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(Array(nb.cells.enumerated()), id: \.element.id) { idx, cell in
                            cellCard(index: idx, cell: cell)
                        }
                    }
                    .padding(16)
                }
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.25))
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
        .task(id: notebookID) {
            if let existing = appState.notebooks.first(where: { $0.id == notebookID }) {
                notebook = existing
            } else {
                let fresh = SQLNotebookDocument(id: notebookID, connectionID: appState.activeProfile?.id)
                notebook = fresh
                await appState.saveNotebook(fresh)
            }
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "book.pages")
                .foregroundStyle(Color.accentColor)

            TextField(
                appState.t("Runbook 标题", "Runbook Title"),
                text: Binding(
                    get: { notebook?.title ?? "" },
                    set: { next in
                        notebook?.title = next
                        persistNotebook()
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .frame(maxWidth: 260)

            Button {
                addCell(kind: .sql)
            } label: {
                Label(appState.t("+ SQL 块", "+ SQL Cell"), systemImage: "terminal")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                addCell(kind: .markdown)
            } label: {
                Label(appState.t("+ Markdown 块", "+ Note Cell"), systemImage: "doc.plaintext")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await runAllSQLCells() }
            } label: {
                if isRunningAll {
                    ProgressView().controlSize(.small)
                } else {
                    Label(appState.t("运行全部", "Run All"), systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isRunningAll || notebook == nil)

            Menu {
                Button(appState.t("导出为 Markdown (.md)...", "Export Markdown (.md)...")) {
                    exportReport(html: false)
                }
                Button(appState.t("导出为交互式 HTML 报告...", "Export HTML Report...")) {
                    exportReport(html: true)
                }
            } label: {
                Label(appState.t("导出报告", "Export"), systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .disabled(notebook == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func cellCard(index: Int, cell: SQLNotebookCell) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("[\(index + 1)]")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.secondary)

                Image(systemName: cell.kind == .sql ? "terminal" : "text.alignleft")
                    .font(.caption)
                    .foregroundStyle(cell.kind == .sql ? Color.accentColor : .purple)

                TextField(
                    cell.kind == .sql ? "SQL Step" : "Markdown Note",
                    text: Binding(
                        get: { notebook?.cells[safe: index]?.title ?? cell.title },
                        set: { next in
                            guard notebook?.cells.indices.contains(index) == true else { return }
                            notebook?.cells[index].title = next
                            persistNotebook()
                        }
                    )
                )
                .textFieldStyle(.plain)
                .font(.subheadline.weight(.semibold))

                Spacer()

                if cell.kind == .sql {
                    if let ms = cell.lastExecutionMs, let rows = cell.lastRowCount {
                        Text(String(format: "%.1f ms · %d rows", ms, rows))
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                    }

                    Button {
                        Task { await runSQLCell(cellID: cell.id) }
                    } label: {
                        if runningCellIDs.contains(cell.id) {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(appState.t("运行", "Run"), systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(runningCellIDs.contains(cell.id))
                }

                Button {
                    moveCell(at: index, delta: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)

                Button {
                    moveCell(at: index, delta: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index >= (notebook?.cells.count ?? 1) - 1)

                Button(role: .destructive) {
                    removeCell(id: cell.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled((notebook?.cells.count ?? 0) <= 1)
            }

            if cell.kind == .markdown {
                TextEditor(
                    text: Binding(
                        get: { notebook?.cells[safe: index]?.content ?? cell.content },
                        set: { next in
                            guard notebook?.cells.indices.contains(index) == true else { return }
                            notebook?.cells[index].content = next
                            persistNotebook()
                        }
                    )
                )
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 72, maxHeight: 160)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                TextEditor(
                    text: Binding(
                        get: { notebook?.cells[safe: index]?.content ?? cell.content },
                        set: { next in
                            guard notebook?.cells.indices.contains(index) == true else { return }
                            notebook?.cells[index].content = next
                            persistNotebook()
                        }
                    )
                )
                .font(.system(size: CGFloat(appState.editorFontSize), design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 90, maxHeight: 220)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if let err = cell.lastError {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        Text(err)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else if let res = resultsByCellID[cell.id] {
                    if res.columns.isEmpty {
                        Text(appState.t("执行完成，影响行数：\(res.affectedRows)", "Executed successfully. Affected rows: \(res.affectedRows)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        FastDataGridView(
                            result: appState.applyMaskingIfNeeded(res),
                            pendingChanges: nil,
                            sortOrder: nil,
                            isEditable: false,
                            rowHeight: appState.gridDensity.rowHeight,
                            fontSize: CGFloat(appState.gridFontSize),
                            onEditCell: nil,
                            onToggleDeleteRow: nil,
                            dialect: appState.connection(for: notebook?.database)?.dialect,
                            language: appState.language
                        )
                        .frame(height: min(260, CGFloat(max(res.rows.count, 1)) * (appState.gridDensity.rowHeight + 2) + 34))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func addCell(kind: SQLNotebookCellKind) {
        guard var nb = notebook else { return }
        let idx = nb.cells.count + 1
        let cell = SQLNotebookCell(
            kind: kind,
            title: kind == .sql ? "SQL Step \(idx)" : "Notes \(idx)",
            content: kind == .sql ? "SELECT 1;" : "## Observation\n"
        )
        nb.cells.append(cell)
        notebook = nb
        persistNotebook()
    }

    private func moveCell(at index: Int, delta: Int) {
        guard var nb = notebook,
              nb.cells.indices.contains(index),
              nb.cells.indices.contains(index + delta) else { return }
        nb.cells.swapAt(index, index + delta)
        notebook = nb
        persistNotebook()
    }

    private func removeCell(id: UUID) {
        guard var nb = notebook else { return }
        nb.cells.removeAll { $0.id == id }
        resultsByCellID.removeValue(forKey: id)
        notebook = nb
        persistNotebook()
    }

    private func persistNotebook() {
        guard let nb = notebook else { return }
        Task { await appState.saveNotebook(nb) }
    }

    private func runAllSQLCells() async {
        guard let nb = notebook else { return }
        isRunningAll = true
        defer { isRunningAll = false }
        for cell in nb.cells where cell.kind == .sql {
            await runSQLCell(cellID: cell.id)
        }
        statusBanner = appState.t("全部 SQL 块执行完成", "Finished executing all SQL cells")
    }

    private func runSQLCell(cellID: UUID) async {
        guard let idx = notebook?.cells.firstIndex(where: { $0.id == cellID }) else { return }
        let rawSQL = notebook?.cells[idx].content ?? ""
        let stmts = SQLStatementSplitter.split(rawSQL)
        guard let firstStmt = stmts.first else { return }

        runningCellIDs.insert(cellID)
        notebook?.cells[idx].lastError = nil
        defer { runningCellIDs.remove(cellID) }

        do {
            let res: QueryResult
            if FederatedQueryParser.rewrite(sql: firstStmt).isFederated {
                res = try await appState.executeFederatedQuery(sql: firstStmt)
            } else {
                guard let conn = appState.connection(for: notebook?.database) else {
                    notebook?.cells[idx].lastError = appState.t("无活动数据库连接", "No active connection.")
                    return
                }
                let limited = SQLSmartLimitAndTemplates.applyDefaultRowLimitIfNeeded(
                    sql: firstStmt,
                    defaultLimit: appState.defaultQueryRowLimit,
                    kind: conn.profile.kind
                )
                await appState.captureUndoBackupIfNeeded(database: notebook?.database, sql: limited.sql)
                res = try await conn.execute(sql: limited.sql)
            }
            resultsByCellID[cellID] = res
            notebook?.cells[idx].lastExecutionMs = res.executionTimeMs
            notebook?.cells[idx].lastRowCount = res.rows.count
            persistNotebook()
        } catch {
            notebook?.cells[idx].lastError = error.localizedDescription
            persistNotebook()
        }
    }

    private func exportReport(html: Bool) {
        guard let nb = notebook else { return }
        let content = html
            ? NotebookExporter.exportHTML(notebook: nb, resultsByCellID: resultsByCellID)
            : NotebookExporter.exportMarkdown(notebook: nb, resultsByCellID: resultsByCellID)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(nb.title.replacingOccurrences(of: " ", with: "_")).\(html ? "html" : "md")"
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
            statusBanner = appState.t("已导出：\(url.lastPathComponent)", "Exported \(url.lastPathComponent)")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
