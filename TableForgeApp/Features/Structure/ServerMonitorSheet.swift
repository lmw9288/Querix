import SwiftUI
import Charts
import TableForgeCore

struct ServerMonitorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum MonitorTab: String, CaseIterable, Identifiable {
        case processes = "Processes"
        case metrics = "Live Metrics"
        case locks = "Lock Waits"
        var id: String { rawValue }
    }

    @State private var selectedTab: MonitorTab = .processes
    @State private var activities: [ServerActivityItem] = []
    @State private var lockWaits: [LockWaitItem] = []
    @State private var metricsHistory: [ServerMetricsSample] = []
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
                        : appState.t("服务器监控、实时趋势与锁等待", "Server Monitor, Metrics & Lock Waits"),
                    systemImage: "waveform.path.ecg"
                )
                .font(.headline)

                Spacer()

                if appState.activeProfile?.kind != .sqlite {
                    Picker("", selection: $selectedTab) {
                        Text(appState.t("进程列表", "Processes")).tag(MonitorTab.processes)
                        Text(appState.t("实时指标", "Live Metrics")).tag(MonitorTab.metrics)
                        Text(appState.t("锁等待 (\(lockWaits.count))", "Locks (\(lockWaits.count))")).tag(MonitorTab.locks)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 270)

                    Toggle(appState.t("3s 自动刷新", "Auto (3s)"), isOn: $autoRefresh)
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
                switch selectedTab {
                case .processes:
                    serverProcessPane
                case .metrics:
                    liveMetricsPane
                case .locks:
                    lockWaitsPane
                }
            }
        }
        .frame(width: 860, height: 540)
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

    private var liveMetricsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            let latest = metricsHistory.last
            HStack(spacing: 12) {
                metricCard(appState.t("总会话", "Total Sessions"), value: "\(latest?.totalSessions ?? activities.count)")
                metricCard(appState.t("活跃查询", "Active Queries"), value: "\(latest?.activeSessions ?? 0)")
                metricCard(appState.t("锁/事件等待", "Waiting"), value: "\(latest?.waitingSessions ?? 0)")
                if let hit = latest?.cacheHitRatio {
                    metricCard(appState.t("缓存命中率", "Cache Hit Ratio"), value: String(format: "%.2f%%", hit))
                }
            }

            if metricsHistory.isEmpty {
                ContentUnavailableView(
                    appState.t("点击刷新或开启 3s 自动刷新收集指标趋势", "Click Refresh or enable 3s Auto-Refresh to plot metrics"),
                    systemImage: "chart.xyaxis.line"
                )
            } else {
                Chart {
                    ForEach(metricsHistory) { sample in
                        LineMark(
                            x: .value("Time", sample.timestamp),
                            y: .value("Count", sample.activeSessions),
                            series: .value("Metric", appState.t("活跃", "Active"))
                        )
                        .foregroundStyle(.blue)
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value("Time", sample.timestamp),
                            y: .value("Count", sample.waitingSessions),
                            series: .value("Metric", appState.t("等待", "Waiting"))
                        )
                        .foregroundStyle(.orange)
                        .interpolationMethod(.catmullRom)
                    }
                }
                .chartLegend(position: .top)
                .frame(height: 290)
                .padding()
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
        }
        .padding()
    }

    private var lockWaitsPane: some View {
        Group {
            if lockWaits.isEmpty {
                ContentUnavailableView(
                    appState.t("当前没有阻塞锁等待", "No Blocking Lock Waits"),
                    systemImage: "lock.open.fill",
                    description: Text(appState.t("当发生行锁/表锁阻塞时，会在此列出阻塞源 PID 与被阻塞 SQL。", "When blocking locks occur, the blocker PID and waiting queries appear here."))
                )
            } else {
                List(lockWaits) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Blocking PID \(item.blockingPID) (\(item.blockingUser))", systemImage: "hand.raised.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                            Text("Waiting PID \(item.waitingPID) (\(item.waitingUser))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                            Spacer()
                            if !item.lockDetail.isEmpty {
                                Text(item.lockDetail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button(appState.t("终止阻塞源", "Kill Blocker"), role: .destructive) {
                                Task { await killSession(pid: item.blockingPID) }
                            }
                            .controlSize(.mini)
                            .disabled(appState.isReadOnlyEffective)
                        }
                        Text("Blocking SQL: \(item.blockingQuery)")
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(2)
                        Text("Waiting SQL:  \(item.waitingQuery)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.bordered)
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
                if let conn = appState.activeConnection {
                    lockWaits = (try? await conn.fetchLockWaits()) ?? []
                    if let sample = try? await conn.fetchServerMetrics() {
                        metricsHistory.append(sample)
                        if metricsHistory.count > 40 { metricsHistory.removeFirst() }
                    }
                }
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
