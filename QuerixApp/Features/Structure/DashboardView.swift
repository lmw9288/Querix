import SwiftUI
import Charts
import QuerixCore

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    let database: String?
    let isActive: Bool

    @State private var resultsByTileID: [UUID: QueryResult] = [:]
    @State private var errorsByTileID: [UUID: String] = [:]
    @State private var loadingTileIDs: Set<UUID> = []
    @State private var autoRefreshSeconds: Int = 0
    @State private var showAddTileSheet: Bool = false

    @State private var draftTitle: String = ""
    @State private var draftSQL: String = ""
    @State private var draftChartKind: DashboardChartKind = .kpi
    @State private var draftComparator: DashboardAlertComparator = .none
    @State private var draftThresholdText: String = ""

    private var connectionTiles: [DashboardTile] {
        guard let connID = appState.activeProfile?.id else { return [] }
        return appState.dashboardTiles.filter { $0.connectionID == connID }
    }

    private var refreshTaskID: String {
        "\(autoRefreshSeconds):\(isActive)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2.fill")
                    .foregroundStyle(Color.accentColor)
                Text(appState.t("实时业务监控看板", "Live Metrics Dashboard"))
                    .font(.headline)

                Spacer()

                Picker(appState.t("自动刷新", "Auto-Refresh"), selection: $autoRefreshSeconds) {
                    Text(appState.t("手动刷新", "Manual")).tag(0)
                    Text("5s").tag(5)
                    Text("15s").tag(15)
                    Text("30s").tag(30)
                }
                .controlSize(.small)
                .frame(maxWidth: 150)

                Button {
                    Task { await refreshAllTiles() }
                } label: {
                    Label(appState.t("全部刷新", "Refresh All"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    draftTitle = ""
                    draftSQL = ""
                    draftChartKind = .kpi
                    draftComparator = .none
                    draftThresholdText = ""
                    showAddTileSheet = true
                } label: {
                    Label(appState.t("新建监控卡片", "Add Tile"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider()

            if connectionTiles.isEmpty {
                Spacer()
                ContentUnavailableView {
                    Label(appState.t("暂无监控卡片", "No Dashboard Tiles Yet"), systemImage: "square.grid.2x2")
                } description: {
                    Text(appState.t("可将 SQL 控制台的指标查询固定为实时卡片，并配置异常阈值告警。", "Pin SQL metric queries here for live KPI & chart monitoring with threshold alerts."))
                } actions: {
                    Button(appState.t("创建第一个卡片", "Create First Tile")) {
                        draftTitle = appState.t("总记录监控", "Sample KPI Count")
                        draftSQL = "SELECT 1 AS count;"
                        showAddTileSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 560), spacing: 14)], spacing: 14) {
                        ForEach(connectionTiles) { tile in
                            tileCard(tile)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .task(id: refreshTaskID) {
            guard isActive else { return }
            await refreshAllTiles()
            guard autoRefreshSeconds > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(autoRefreshSeconds) * 1_000_000_000)
                guard !Task.isCancelled else { break }
                await refreshAllTiles()
            }
        }
        .sheet(isPresented: $showAddTileSheet) {
            addTileSheet
        }
    }

    private func tileCard(_ tile: DashboardTile) -> some View {
        let res = resultsByTileID[tile.id]
        let isAlertTriggered = checkAlertTriggered(tile: tile, result: res)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isAlertTriggered ? Color.red : Color.green)
                    .frame(width: 8, height: 8)
                Text(tile.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if isAlertTriggered {
                    Text(appState.t("阈值告警", "ALERT"))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.18))
                        .foregroundStyle(.red)
                        .clipShape(Capsule())
                }
                Button {
                    Task { await refreshTile(tile) }
                } label: {
                    if loadingTileIDs.contains(tile.id) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .buttonStyle(.borderless)

                Button {
                    appState.openNewSQLConsole(database: tile.database ?? database, initialTitle: tile.title, initialSQL: tile.sql)
                } label: {
                    Image(systemName: "terminal")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(appState.t("在 SQL 控制台打开", "Open in SQL Console"))

                Button(role: .destructive) {
                    removeTile(tile.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            if let err = errorsByTileID[tile.id] {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 110)
            } else if let res {
                switch tile.chartKind {
                case .kpi:
                    let primaryText = res.rows.first?.first?.displayText ?? "—"
                    let colName = res.columns.first?.name ?? ""
                    VStack(alignment: .leading, spacing: 4) {
                        Text(primaryText)
                            .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(isAlertTriggered ? .red : .primary)
                        if !colName.isEmpty {
                            Text(colName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if res.columns.count > 1 {
                            Text(res.rows.first?.dropFirst().enumerated().map { idx, val in
                                "\(res.columns[idx + 1].name): \(val.displayText)"
                            }.joined(separator: "  ·  ") ?? "")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)

                case .bar, .line:
                    tileChartView(tile: tile, result: res)
                        .frame(height: 150)
                }
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .frame(height: 120)
            }

            HStack {
                Text(tile.sql.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer()
                if let res {
                    Text(String(format: "%.0f ms", res.executionTimeMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(12)
        .background(isAlertTriggered ? Color.red.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isAlertTriggered ? Color.red.opacity(0.55) : Color.secondary.opacity(0.18), lineWidth: isAlertTriggered ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func tileChartView(tile: DashboardTile, result: QueryResult) -> some View {
        let points: [(label: String, value: Double)] = result.rows.prefix(24).enumerated().compactMap { idx, row -> (label: String, value: Double)? in
            guard !row.isEmpty else { return nil }
            let label = row.count > 1 ? row[0].displayText : "#\(idx + 1)"
            let rawNum = row.count > 1 ? row[1] : row[0]
            let val: Double
            switch rawNum {
            case .integer(let v): val = Double(v)
            case .real(let v): val = v
            default: val = Double(rawNum.displayText) ?? 0
            }
            return (label, val)
        }

        if points.isEmpty {
            Text(appState.t("无可绘制的数值数据", "No numeric data to chart"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, pt in
                    if tile.chartKind == .bar {
                        BarMark(
                            x: .value("Category", pt.label),
                            y: .value("Value", pt.value)
                        )
                        .foregroundStyle(Color.accentColor.gradient)
                    } else {
                        LineMark(
                            x: .value("Category", pt.label),
                            y: .value("Value", pt.value)
                        )
                        .interpolationMethod(.catmullRom)
                        PointMark(
                            x: .value("Category", pt.label),
                            y: .value("Value", pt.value)
                        )
                    }
                }
            }
        }
    }

    private var addTileSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("新建监控卡片", "Add Dashboard Tile"))
                .font(.headline)

            TextField(appState.t("卡片标题（如：卡住订单数）", "Tile Title"), text: $draftTitle)
                .textFieldStyle(.roundedBorder)

            Picker(appState.t("展示形式", "Visualization"), selection: $draftChartKind) {
                ForEach(DashboardChartKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            TextEditor(text: $draftSQL)
                .font(.system(size: 12, design: .monospaced))
                .frame(height: 110)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 8) {
                Picker(appState.t("告警阈值", "Alert Rule"), selection: $draftComparator) {
                    Text(appState.t("无告警", "None")).tag(DashboardAlertComparator.none)
                    Text(appState.t("首列 >", "Value >")).tag(DashboardAlertComparator.greaterThan)
                    Text(appState.t("首列 <", "Value <")).tag(DashboardAlertComparator.lessThan)
                }
                .frame(maxWidth: 160)

                if draftComparator != .none {
                    TextField("100", text: $draftThresholdText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
                Spacer()
            }

            HStack {
                Spacer()
                Button(appState.t("取消", "Cancel")) { showAddTileSheet = false }
                Button(appState.t("添加", "Add")) {
                    let threshold = Double(draftThresholdText.trimmingCharacters(in: .whitespacesAndNewlines))
                    let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? appState.t("监控指标", "Metric")
                        : draftTitle
                    Task {
                        await appState.addDashboardTile(
                            title: title,
                            sql: draftSQL,
                            database: database,
                            chartKind: draftChartKind,
                            alertComparator: draftComparator,
                            alertThreshold: threshold
                        )
                        showAddTileSheet = false
                        await refreshAllTiles()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftSQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func refreshAllTiles() async {
        for tile in connectionTiles {
            await refreshTile(tile)
        }
    }

    private func refreshTile(_ tile: DashboardTile) async {
        loadingTileIDs.insert(tile.id)
        errorsByTileID.removeValue(forKey: tile.id)
        defer { loadingTileIDs.remove(tile.id) }
        do {
            let res: QueryResult
            if FederatedQueryParser.rewrite(sql: tile.sql).isFederated {
                res = try await appState.executeFederatedQuery(sql: tile.sql)
            } else {
                guard let conn = appState.connection(for: tile.database ?? database) else {
                    errorsByTileID[tile.id] = appState.t("无活动连接", "No active connection")
                    return
                }
                res = try await conn.execute(sql: tile.sql)
            }
            resultsByTileID[tile.id] = res
        } catch {
            errorsByTileID[tile.id] = error.localizedDescription
        }
    }

    private func removeTile(_ id: UUID) {
        var next = appState.dashboardTiles
        next.removeAll { $0.id == id }
        resultsByTileID.removeValue(forKey: id)
        errorsByTileID.removeValue(forKey: id)
        Task { await appState.saveDashboardTilesList(next) }
    }

    private func checkAlertTriggered(tile: DashboardTile, result: QueryResult?) -> Bool {
        guard tile.alertComparator != .none,
              let threshold = tile.alertThreshold,
              let cell = result?.rows.first?.first else { return false }
        let num: Double? = {
            switch cell {
            case .integer(let v): return Double(v)
            case .real(let v): return v
            default: return Double(cell.displayText)
            }
        }()
        guard let num else { return false }
        switch tile.alertComparator {
        case .greaterThan: return num > threshold
        case .lessThan: return num < threshold
        case .none: return false
        }
    }
}
