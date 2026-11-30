import SwiftUI
import TableForgeCore

struct ServerMonitorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var activities: [ServerActivityItem] = []
    @State private var sqliteInfo: SQLiteMaintenanceInfo?
    @State private var maintenanceOutput: String?
    @State private var isLoading: Bool = false
    @State private var autoRefresh: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(
                    appState.activeProfile?.kind == .sqlite
                        ? appState.t("SQLite 维护与健康检查", "SQLite Maintenance & Health")
                        : appState.t("活跃会话与进程监控", "Server Activity & Processes"),
                    systemImage: "waveform.path.ecg"
                )
                .font(.headline)

                Spacer()

                if appState.activeProfile?.kind != .sqlite {
                    Toggle(appState.t("每 3 秒自动刷新", "Auto-Refresh (3s)"), isOn: $autoRefresh)
                        .toggleStyle(.checkbox)
                }

                Button {
                    Task { await reload() }
                } label: {
                    Label(appState.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }

                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(8)
                Divider()
            }

            if appState.activeProfile?.kind == .sqlite {
                sqliteMaintenancePane
            } else {
                serverProcessPane
            }
        }
        .frame(width: 820, height: 500)
        .onAppear {
            Task { await reload() }
        }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled {
                    await reload()
                }
            }
        }
    }

    private var sqliteMaintenancePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let info = sqliteInfo {
                HStack(spacing: 16) {
                    metricCard(appState.t("页大小", "Page Size"), value: "\(info.pageSize) B")
                    metricCard(appState.t("总页数", "Total Pages"), value: "\(info.pageCount)")
                    metricCard(appState.t("空闲页", "Freelist"), value: "\(info.freelistCount)")
                    metricCard(appState.t("可回收空间", "Reclaimable"), value: ByteCountFormatter.string(fromByteCount: info.reclaimableBytes, countStyle: .file))
                    metricCard("Journal Mode", value: info.journalMode.uppercased())
                }
            }

            HStack(spacing: 10) {
                Button(appState.t("执行 VACUUM（整理碎片）", "Run VACUUM")) {
                    Task { await runSQLiteCommand("VACUUM;") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(appState.isReadOnlyEffective)

                Button(appState.t("执行 ANALYZE（更新统计）", "Run ANALYZE")) {
                    Task { await runSQLiteCommand("ANALYZE;") }
                }
                .disabled(appState.isReadOnlyEffective)

                Button(appState.t("完整性检查 (integrity_check)", "Integrity Check")) {
                    Task { await runSQLiteCommand("PRAGMA integrity_check;") }
                }

                Button(appState.t("WAL Checkpoint", "WAL Checkpoint")) {
                    Task { await runSQLiteCommand("PRAGMA wal_checkpoint(TRUNCATE);") }
                }
                .disabled(appState.isReadOnlyEffective)
            }

            if let maintenanceOutput {
                ScrollView {
                    Text(maintenanceOutput)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Spacer()
        }
        .padding()
    }

    private func metricCard(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private var serverProcessPane: some View {
        Group {
            if activities.isEmpty {
                ContentUnavailableView(
                    appState.t("暂无活跃进程信息", "No Server Activity"),
                    systemImage: "waveform.path.ecg"
                )
            } else {
                Table(activities) {
                    TableColumn("PID") { item in
                        Text(item.pid).font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 55, ideal: 75)

                    TableColumn(appState.t("用户", "User")) { item in
                        Text(item.user).font(.caption)
                    }
                    .width(min: 80, ideal: 110)

                    TableColumn(appState.t("库", "DB")) { item in
                        Text(item.database).font(.caption)
                    }
                    .width(min: 70, ideal: 100)

                    TableColumn(appState.t("状态", "State")) { item in
                        HStack(spacing: 4) {
                            if item.isWaiting {
                                Image(systemName: "hourglass").foregroundStyle(.orange)
                            }
                            Text(item.state)
                                .font(.caption)
                                .foregroundStyle(item.isWaiting ? .orange : .primary)
                        }
                    }
                    .width(min: 80, ideal: 110)

                    TableColumn(appState.t("耗时", "Time")) { item in
                        Text(item.durationText).font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 55, ideal: 70)

                    TableColumn("SQL") { item in
                        Text(item.query)
                            .font(.system(.caption2, design: .monospaced))
                            .lineLimit(2)
                    }
                    .width(min: 180, ideal: 260)

                    TableColumn(appState.t("操作", "Action")) { item in
                        Button(appState.t("终止", "Kill"), role: .destructive) {
                            Task { await killSession(pid: item.pid) }
                        }
                        .controlSize(.mini)
                        .disabled(appState.isReadOnlyEffective)
                    }
                    .width(min: 55, ideal: 65)
                }
            }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            if appState.activeProfile?.kind == .sqlite {
                sqliteInfo = try await appState.fetchSQLiteMaintenanceInfo()
            } else {
                activities = try await appState.fetchServerActivity()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func killSession(pid: String) async {
        do {
            try await appState.killServerSession(pid: pid)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runSQLiteCommand(_ sql: String) async {
        guard let conn = appState.activeConnection else { return }
        errorMessage = nil
        do {
            let res = try await conn.execute(sql: sql)
            let lines = res.rows.map { $0.map(\.displayText).joined(separator: " | ") }
            maintenanceOutput = "\(sql)\n" + (lines.isEmpty ? "OK (\(String(format: "%.1f ms", res.executionTimeMs)))" : lines.joined(separator: "\n"))
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
