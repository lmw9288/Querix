import SwiftUI
import AppKit
import TableForgeCore

struct RowUndoSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case undoBackups = "Undo"
        case tickets = "Tickets"
        var id: String { rawValue }
    }

    @State private var selectedTab: Tab = .undoBackups
    @State private var selectedSnapshotID: UUID?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isRestoring = false

    @State private var ticketTitle = ""
    @State private var forwardSQL = ""
    @State private var rollbackSQL = ""
    @State private var ticketNotes = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("行级回滚快照与变更工单包", "Row Undo Snapshots & Change Tickets"), systemImage: "arrow.uturn.backward.circle")
                    .font(.headline)
                Spacer()
                Picker("", selection: $selectedTab) {
                    Text(appState.t("行级 Undo 备份 (\(appState.rowUndoSnapshots.count))", "Row Undo Backups (\(appState.rowUndoSnapshots.count))")).tag(Tab.undoBackups)
                    Text(appState.t("变更工单包 (\(appState.changeTickets.count))", "Change Tickets (\(appState.changeTickets.count))")).tag(Tab.tickets)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)

                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            if let statusMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(statusMessage).font(.caption)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.08))
                Divider()
            }
            if let errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(errorMessage).font(.caption)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if selectedTab == .undoBackups {
                undoContent
            } else {
                ticketsContent
            }
        }
        .frame(width: 820, height: 540)
    }

    private var undoContent: some View {
        let selected = appState.rowUndoSnapshots.first(where: { $0.id == selectedSnapshotID }) ?? appState.rowUndoSnapshots.first
        return HSplitView {
            List(selection: $selectedSnapshotID) {
                if appState.rowUndoSnapshots.isEmpty {
                    Text(appState.t("暂无行级备份。开启设置后，执行 UPDATE/DELETE 前会自动抓取受影响旧行。", "No row backups yet. Automatically captured before single-table UPDATE/DELETE."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(appState.rowUndoSnapshots) { snap in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(snap.operationVerb)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.16))
                                    .foregroundStyle(.orange)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                Text(snap.tableName)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text("\(snap.rows.count) rows")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(snap.connectionName) · \(snap.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .tag(snap.id)
                    }
                }
            }
            .frame(minWidth: 260, maxWidth: 300)

            if let selected {
                VStack(alignment: .leading, spacing: 10) {
                    Text(appState.t("原始执行的写 SQL", "Executed Mutating SQL"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(selected.originalSQL)
                        .font(.system(.caption, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                    HStack {
                        Text(appState.t("自动生成的逆向还原 SQL（\(selected.rows.count) 行）", "Generated Reverse Restore SQL (\(selected.rows.count) rows)"))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(appState.t("在控制台打开", "Open in Console")) {
                            appState.openNewSQLConsole(database: selected.database, initialTitle: "Undo \(selected.tableName)", initialSQL: selected.restoreSQL)
                            dismiss()
                        }
                        .controlSize(.small)
                        Button(appState.t("复制还原脚本", "Copy Restore SQL")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(selected.restoreSQL, forType: .string)
                            statusMessage = appState.t("已复制逆向还原 SQL", "Copied restore SQL")
                        }
                        .controlSize(.small)
                    }

                    ScrollView {
                        Text(selected.restoreSQL)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    HStack {
                        Spacer()
                        Button {
                            Task { await executeRestore(selected) }
                        } label: {
                            if isRestoring {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(appState.t("立即执行恢复还原", "Restore Rows Now"), systemImage: "arrow.uturn.backward")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isRestoring || appState.activeProfile?.id != selected.connectionID || appState.isReadOnlyEffective)
                    }
                }
                .padding(14)
            } else {
                Spacer()
            }
        }
    }

    private var ticketsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField(appState.t("工单标题（如：新增用户积分索引）", "Change Ticket Title"), text: $ticketTitle)
                    .textFieldStyle(.roundedBorder)
                Button(appState.t("保存为工单并导出 Markdown 评审单", "Save & Export PR Markdown")) {
                    Task { await saveAndExportTicket() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(ticketTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || forwardSQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.t("正向变更 SQL (Forward)", "Forward Migration SQL"))
                        .font(.caption.bold())
                    TextEditor(text: $forwardSQL)
                        .font(.system(size: 12, design: .monospaced))
                        .border(Color.secondary.opacity(0.2))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.t("回滚预案 SQL (Rollback)", "Rollback SQL"))
                        .font(.caption.bold())
                    TextEditor(text: $rollbackSQL)
                        .font(.system(size: 12, design: .monospaced))
                        .border(Color.secondary.opacity(0.2))
                }
            }
            .frame(height: 180)

            TextField(appState.t("变更说明与回滚验证备注（可选）", "Notes & verification checklist (optional)"), text: $ticketNotes)
                .textFieldStyle(.roundedBorder)

            Divider()

            List(appState.changeTickets) { ticket in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ticket.title).font(.callout.weight(.medium))
                        Text("\(ticket.sourceEnv) → \(ticket.targetEnv) · \(ticket.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(appState.t("载入编辑器", "Load")) {
                        ticketTitle = ticket.title
                        forwardSQL = ticket.forwardSQL
                        rollbackSQL = ticket.rollbackSQL
                        ticketNotes = ticket.notes
                    }
                    .controlSize(.small)
                }
            }
            .listStyle(.bordered)
        }
        .padding(14)
    }

    private func executeRestore(_ snap: RowUndoSnapshot) async {
        guard let conn = appState.connection(for: snap.database) else {
            errorMessage = appState.t("未连接到目标数据库。", "Target connection is not active.")
            return
        }
        isRestoring = true
        errorMessage = nil
        defer { isRestoring = false }

        do {
            let stmts = SQLStatementSplitter.split(snap.restoreSQL)
            let affected = try await conn.executeBatch(statements: stmts, inTransaction: true)
            await appState.recordWriteAudit(
                database: snap.database,
                sql: "-- Row Undo Restore (\(snap.tableName))\n\(snap.restoreSQL)",
                affectedRows: affected,
                succeeded: true,
                errorMessage: nil
            )
            statusMessage = appState.t("已成功恢复还原 \(snap.rows.count) 行记录", "Successfully restored \(snap.rows.count) row(s)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveAndExportTicket() async {
        let ticket = ChangeTicket(
            title: ticketTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceEnv: appState.activeProfile?.name ?? "Source",
            targetEnv: appState.activeProfile?.environment.shortTag ?? "PROD",
            forwardSQL: forwardSQL,
            rollbackSQL: rollbackSQL,
            notes: ticketNotes
        )
        await appState.saveChangeTicket(ticket)

        let md = """
        # Change Ticket: \(ticket.title)

        - **Target**: \(ticket.sourceEnv) (`\(ticket.targetEnv)`)
        - **Created**: \(ISO8601DateFormatter().string(from: ticket.createdAt))
        - **Notes**: \(ticket.notes.isEmpty ? "N/A" : ticket.notes)

        ## Forward SQL
        ```sql
        \(ticket.forwardSQL)
        ```

        ## Rollback SQL
        ```sql
        \(ticket.rollbackSQL)
        ```
        """
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "change_ticket.md"
        if panel.runModal() == .OK, let url = panel.url {
            try? md.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = appState.t("已保存工单并导出变更评审文档", "Saved ticket & exported Markdown review bundle")
        }
    }
}
