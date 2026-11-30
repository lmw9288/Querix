import SwiftUI
import AppKit
import TableForgeCore

struct SQLConsoleView: View {
    @Environment(AppState.self) private var appState
    let consoleID: UUID
    let database: String?

    @State private var sqlText: String = ""
    @State private var selectedDatabase: String?
    @State private var hasInitializedStarterSQL: Bool = false
    @State private var selectedText: String = ""
    @State private var cursorOffset: Int = 0
    @State private var results: [QueryResult] = []
    @State private var selectedResultIndex: Int = 0
    @State private var resultSearchText: String = ""
    @State private var cachedFilteredResult: QueryResult?
    @State private var selectedCell: (row: Int, column: String)?
    @State private var showCellTransformBar: Bool = true
    @State private var isRunning: Bool = false
    @State private var errorMessage: String?
    @State private var statusBanner: String?
    @State private var showHistoryPopover: Bool = false
    @State private var showSavedQueriesPopover: Bool = false
    @State private var showAIAssistant: Bool = false
    @State private var pinnedResults: [PinnedQueryResult] = []
    @State private var selectedPinnedID: UUID?
    @State private var showChartMode: Bool = false
    @State private var visualExplainSummary: ExplainPlanSummary?
    @State private var showVisualExplain: Bool = true
    @State private var showResultDiffSheet: Bool = false
    @State private var quickLookTarget: (row: Int, col: ColumnMetadata, val: CellValue)?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            HSplitView {
                VSplitView {
                    SQLEditorTextView(
                        text: $sqlText,
                        selectedText: $selectedText,
                        cursorOffset: $cursorOffset,
                        autocompleteIdentifiers: appState.allKnownIdentifiers,
                        columnsByTable: appState.cachedColumnsByTable,
                        fontSize: CGFloat(appState.editorFontSize),
                        onRunCurrent: {
                            triggerRunCurrentOrSelection()
                        },
                        onRunAll: {
                            triggerRun(selectionOnly: false)
                        }
                    )
                    .frame(minHeight: 150)

                    resultsPane
                        .frame(minHeight: 180)
                }

                if showAIAssistant {
                    AIAssistantPanel(
                        currentSQL: sqlText,
                        lastError: errorMessage,
                        onInsertSQL: { generated in
                            sqlText = generated
                        },
                        onRunSQL: { generated in
                            sqlText = generated
                            triggerRun(selectionOnly: false)
                        }
                    )
                }
            }
        }
        .onAppear {
            if !hasInitializedStarterSQL {
                hasInitializedStarterSQL = true
                if let saved = appState.sqlSessions[consoleID] {
                    sqlText = saved.sqlText
                    selectedDatabase = saved.database ?? database
                    results = saved.results
                    selectedResultIndex = saved.selectedResultIndex
                    errorMessage = saved.errorMessage
                    statusBanner = saved.statusBanner
                    pinnedResults = saved.pinnedResults
                    updateFilteredResultCache()
                } else {
                    selectedDatabase = database ?? appState.activeDatabases.first
                    if let customSQL = appState.initialSQLByConsoleID.removeValue(forKey: consoleID) {
                        sqlText = customSQL
                    } else {
                        sqlText = starterSQL(for: appState.activeProfile?.kind ?? .sqlite)
                    }
                    persistSession()
                }
            }
        }
        .onChange(of: sqlText) { _, _ in persistSession() }
        .onChange(of: selectedDatabase) { _, _ in persistSession() }
        .onChange(of: resultSearchText) { _, _ in updateFilteredResultCache() }
        .onChange(of: selectedResultIndex) { _, _ in updateFilteredResultCache() }
        .sheet(isPresented: $showResultDiffSheet) {
            ResultDiffSheet(candidates: diffCandidates)
        }
        .sheet(item: Binding(
            get: { quickLookTarget.map { QuickLookWrapper(row: $0.row, col: $0.col, val: $0.val) } },
            set: { if $0 == nil { quickLookTarget = nil } }
        )) { item in
            CellQuickLookSheet(
                rowIndex: item.row,
                column: item.col,
                value: item.val,
                isEditable: false,
                onApplyValue: nil
            )
        }
    }

    private struct QuickLookWrapper: Identifiable {
        let id = UUID()
        let row: Int
        let col: ColumnMetadata
        let val: CellValue
    }

    private func starterSQL(for kind: DatabaseKind) -> String {
        switch kind {
        case .sqlite:
            return """
            \(appState.t("-- 按 Cmd+Enter 执行当前语句", "-- Press Cmd+Enter to execute query"))
            SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') ORDER BY name;
            """
        case .mysql:
            return """
            \(appState.t("-- 按 Cmd+Enter 执行当前语句", "-- Press Cmd+Enter to execute query"))
            SHOW TABLES;
            """
        case .postgresql:
            return """
            \(appState.t("-- 按 Cmd+Enter 执行当前语句", "-- Press Cmd+Enter to execute query"))
            SELECT table_schema, table_name, table_type
            FROM information_schema.tables
            WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
            ORDER BY table_name;
            """
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if isRunning {
                Button {
                    Task {
                        await appState.connection(for: activeDatabase)?.cancelCurrentQuery()
                    }
                } label: {
                    Label(appState.t("停止", "Cancel"), systemImage: "stop.fill")
                }
                .tint(.red)
            } else {
                Button {
                    triggerRunCurrentOrSelection()
                } label: {
                    Label(
                        selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? appState.t("运行当前 (⌘↩)", "Run Current (⌘↩)")
                            : appState.t("运行选中 (⌘↩)", "Run Selection (⌘↩)"),
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    triggerRun(selectionOnly: false)
                } label: {
                    Label(appState.t("运行全部 (⇧⌘↩)", "Run All (⇧⌘↩)"), systemImage: "play")
                }
                .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    triggerExplain()
                } label: {
                    Label(appState.t("执行计划", "Explain"), systemImage: "gauge.with.dots.needle.33percent")
                }
                .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(appState.t("查看当前语句执行计划 (EXPLAIN)", "Explain current query execution plan"))
            }

            Divider().frame(height: 18)

            Button {
                sqlText = SQLFormatter.format(sqlText)
            } label: {
                Label(appState.t("格式化", "Format"), systemImage: "text.alignleft")
            }
            .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Menu {
                Button("SELECT ... WHERE ... LIMIT") {
                    insertSnippet("SELECT *\nFROM table_name\nWHERE condition = 'value'\nORDER BY id DESC\nLIMIT 100;\n")
                }
                Button(appState.t("GROUP BY 与计数", "GROUP BY & COUNT")) {
                    insertSnippet("SELECT column_name, COUNT(*) AS cnt\nFROM table_name\nGROUP BY column_name\nORDER BY cnt DESC\nLIMIT 50;\n")
                }
                Button(appState.t("LEFT JOIN 模板", "LEFT JOIN Template")) {
                    insertSnippet("SELECT a.*, b.*\nFROM table_a a\nLEFT JOIN table_b b ON b.a_id = a.id\nLIMIT 100;\n")
                }
                Button("INSERT INTO ...") {
                    insertSnippet("INSERT INTO table_name (col1, col2)\nVALUES ('val1', 'val2');\n")
                }
                Button("UPDATE ... WHERE ...") {
                    insertSnippet("UPDATE table_name\nSET col1 = 'new_val'\nWHERE id = 1;\n")
                }
                Divider()
                Button(appState.t("活跃进程 / 正在执行的查询", "Active Processes / Queries")) {
                    let kind = appState.activeProfile?.kind ?? .sqlite
                    switch kind {
                    case .mysql: insertSnippet("SHOW FULL PROCESSLIST;\n")
                    case .postgresql: insertSnippet("SELECT pid, state, usename, query_start, left(query, 120) AS query FROM pg_stat_activity WHERE state != 'idle';\n")
                    case .sqlite: insertSnippet("PRAGMA table_list;\n")
                    }
                }
            } label: {
                Label(appState.t("代码片段", "Snippets"), systemImage: "text.badge.plus")
            }
            .help(appState.t("插入 SQL 模板片段（⌘/ 切换注释）", "Insert SQL Snippet (⌘/ Toggle Comment)"))

            Button {
                showSavedQueriesPopover.toggle()
            } label: {
                Label(appState.t("收藏", "Saved"), systemImage: "star")
            }
            .popover(isPresented: $showSavedQueriesPopover, arrowEdge: .bottom) {
                SavedQueriesPopover(
                    currentSQL: sqlText,
                    activeDatabase: activeDatabase,
                    onInsert: { savedSQL in
                        sqlText = savedSQL
                        showSavedQueriesPopover = false
                    },
                    onRun: { savedSQL in
                        sqlText = savedSQL
                        showSavedQueriesPopover = false
                        triggerRun(selectionOnly: false)
                    }
                )
            }

            Menu {
                Button(appState.t("打开本地 .sql 文件...", "Open .sql File...")) {
                    openSQLFileFromDisk()
                }
                Button(appState.t("保存为 .sql 文件...", "Save to .sql File...")) {
                    saveSQLFileToDisk()
                }
            } label: {
                Label(appState.t("脚本", "File"), systemImage: "doc")
            }

            Button {
                showHistoryPopover.toggle()
            } label: {
                Label(appState.t("历史记录", "History"), systemImage: "clock.arrow.circlepath")
            }
            .popover(isPresented: $showHistoryPopover, arrowEdge: .bottom) {
                historyListPopover
            }

            Button {
                sqlText = ""
                results = []
                selectedPinnedID = nil
                visualExplainSummary = nil
                selectedCell = nil
                resultSearchText = ""
                errorMessage = nil
                statusBanner = nil
                persistSession()
            } label: {
                Label(appState.t("清空", "Clear"), systemImage: "trash")
            }

            if appState.activeDatabases.count > 1 {
                Divider().frame(height: 18)
                Picker("DB", selection: Binding(
                    get: { selectedDatabase ?? appState.activeDatabases.first ?? "" },
                    set: { selectedDatabase = $0 }
                )) {
                    ForEach(appState.activeDatabases, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 160)
                .help(appState.t("当前 SQL 控制台目标数据库", "Target database for this SQL tab"))
            }

            Spacer()

            Button {
                showAIAssistant.toggle()
            } label: {
                Label(appState.t("AI 助手", "AI Assistant"), systemImage: "sparkles")
            }
            .tint(showAIAssistant ? .accentColor : .secondary)

            if results.indices.contains(selectedResultIndex) {
                Menu {
                    ForEach(ExportFormat.allCases, id: \.self) { fmt in
                        Button(appState.t("导出结果为 \(fmt.rawValue)...", "Export Result as \(fmt.rawValue)...")) {
                            exportActiveResult(format: fmt)
                        }
                    }
                } label: {
                    Label(appState.t("导出", "Export"), systemImage: "square.and.arrow.up")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var resultsPane: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(12)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if results.count > 1 || !pinnedResults.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(appState.t("结果集:", "Results:"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(results.indices, id: \.self) { idx in
                            let isCurrent = selectedPinnedID == nil && selectedResultIndex == idx
                            Button(appState.t("结果 \(idx + 1)（\(results[idx].rows.count) 行）", "Set \(idx + 1) (\(results[idx].rows.count) rows)")) {
                                selectedPinnedID = nil
                                selectedResultIndex = idx
                            }
                            .buttonStyle(.bordered)
                            .tint(isCurrent ? .accentColor : .secondary)
                            .controlSize(.small)
                        }
                        ForEach(pinnedResults) { pinned in
                            let isCurrent = selectedPinnedID == pinned.id
                            HStack(spacing: 3) {
                                Button {
                                    selectedPinnedID = pinned.id
                                } label: {
                                    Label("\(pinned.title) (\(pinned.result.rows.count))", systemImage: "pin.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(isCurrent ? .orange : .secondary)
                                .controlSize(.small)

                                Button {
                                    pinnedResults.removeAll { $0.id == pinned.id }
                                    if selectedPinnedID == pinned.id { selectedPinnedID = nil }
                                    persistSession()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                Divider()
            }

            if let displayedPair = activeResultPair {
                let rawResult = displayedPair.raw
                let activeResult = displayedPair.filtered
                if rawResult.columns.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                        Text(appState.t("语句执行成功，影响行数：\(rawResult.affectedRows)", "Statement executed successfully. Affected rows: \(rawResult.affectedRows)"))
                            .font(.callout)
                        Text(String(format: "%.2f ms", rawResult.executionTimeMs))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(appState.t("搜索查询结果...", "Filter query results..."), text: $resultSearchText)
                            .textFieldStyle(.plain)
                            .font(.caption)
                        if !resultSearchText.isEmpty {
                            Text("\(activeResult.rows.count) / \(rawResult.rows.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                resultSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                        Spacer()

                        if visualExplainSummary != nil && selectedPinnedID == nil {
                            Button {
                                showVisualExplain.toggle()
                            } label: {
                                Label(showVisualExplain ? appState.t("原表", "Raw") : appState.t("执行计划图", "Plan Tree"), systemImage: "gauge.with.dots.needle.33percent")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        Button {
                            showChartMode.toggle()
                        } label: {
                            Label(appState.t("图表", "Chart"), systemImage: showChartMode ? "tablecells" : "chart.bar")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .tint(showChartMode ? .accentColor : .secondary)
                        .controlSize(.mini)

                        if selectedPinnedID == nil {
                            Button {
                                pinCurrentResult(rawResult)
                            } label: {
                                Label(appState.t("固定", "Pin"), systemImage: "pin")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help(appState.t("固定此结果集以便对比", "Pin result for comparison"))
                        }

                        if diffCandidates.count >= 2 {
                            Button {
                                showResultDiffSheet = true
                            } label: {
                                Label(appState.t("对比", "Diff"), systemImage: "square.split.2x1")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                    Divider()

                    if let plan = visualExplainSummary, showVisualExplain, selectedPinnedID == nil {
                        ExplainPlanView(summary: plan) {
                            appState.showAIAgentPanel = true
                            appState.sendAgentMessage(
                                appState.t("请分析当前 SQL 与执行计划瓶颈并给出优化建议：\n```sql\n\(sqlText)\n```", "Analyze this SQL and execution plan for bottlenecks:\n```sql\n\(sqlText)\n```"),
                                includeTabContext: true
                            )
                        }
                    } else if showChartMode {
                        ResultChartView(result: activeResult)
                    } else {
                        FastDataGridView(
                            result: activeResult,
                            pendingChanges: nil,
                            sortOrder: nil,
                            isEditable: false,
                            rowHeight: appState.gridDensity.rowHeight,
                            fontSize: CGFloat(appState.gridFontSize),
                            onSortColumn: nil,
                            onEditCell: nil,
                            onToggleDeleteRow: nil,
                            onSelectCell: { rowIdx, columnName in
                                selectedCell = (rowIdx, columnName)
                                showCellTransformBar = true
                            },
                            onQuickLookCell: { rowIdx, columnName in
                                if let colIdx = activeResult.columns.firstIndex(where: { $0.name == columnName }),
                                   rowIdx >= 0, rowIdx < activeResult.rows.count,
                                   colIdx < activeResult.rows[rowIdx].count {
                                    quickLookTarget = (rowIdx, activeResult.columns[colIdx], activeResult.rows[rowIdx][colIdx])
                                }
                            },
                            dialect: appState.connection(for: activeDatabase)?.dialect,
                            language: appState.language
                        )

                        if showCellTransformBar,
                           let cell = selectedCell,
                           cell.row >= 0,
                           cell.row < activeResult.rows.count,
                           let colIdx = activeResult.columns.firstIndex(where: { $0.name == cell.column }),
                           colIdx < activeResult.rows[cell.row].count {
                            Divider()
                            CellTransformBar(
                                rowIndex: cell.row,
                                column: activeResult.columns[colIdx],
                                value: activeResult.rows[cell.row][colIdx],
                                isEditable: false,
                                onApplyValue: nil,
                                onClose: {
                                    showCellTransformBar = false
                                }
                            )
                        }
                    }
                }
            } else if isRunning {
                Spacer()
                ProgressView(appState.t("正在执行查询...", "Executing query..."))
                Spacer()
            } else {
                Spacer()
                Text(appState.t("运行 SQL 查询以查看结果。", "Run a query to inspect results."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Divider()

            HStack {
                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(appState.t("就绪", "Ready"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if results.indices.contains(selectedResultIndex) {
                    let res = results[selectedResultIndex]
                    Text(appState.t("\(res.rows.count) 行 • \(String(format: "%.1f ms", res.executionTimeMs))", "\(res.rows.count) row(s) • \(String(format: "%.1f ms", res.executionTimeMs))"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
    }

    private var historyListPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(appState.t("最近查询历史", "Recent Query History"))
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            Divider()
            if appState.history.isEmpty {
                Text(appState.t("暂无查询历史记录。", "No query history yet."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                List(appState.history.prefix(30)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(item.succeeded ? .green : .red)
                                .font(.caption)
                            Text(String(format: "%.1f ms", item.durationMs))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(item.executedAt, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(item.sql)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        sqlText = item.sql
                        showHistoryPopover = false
                    }
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 420, height: 340)
    }

    private func triggerRunCurrentOrSelection() {
        let trimmedSel = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSel.isEmpty {
            triggerRun(selectionOnly: true)
            return
        }
        if let current = SQLFormatter.statementAtCursor(in: sqlText, utf16Offset: cursorOffset) {
            runCheckedStatements([current])
        }
    }

    private func triggerExplain() {
        let targetSQL: String?
        let trimmedSel = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSel.isEmpty {
            targetSQL = SQLStatementSplitter.split(trimmedSel).first
        } else {
            targetSQL = SQLFormatter.statementAtCursor(in: sqlText, utf16Offset: cursorOffset)
        }
        guard let stmt = targetSQL, !stmt.isEmpty else { return }
        let kind = appState.activeProfile?.kind ?? .sqlite
        let explainSQL: String
        switch kind {
        case .sqlite:
            explainSQL = "EXPLAIN QUERY PLAN \(stmt)"
        case .mysql:
            explainSQL = "EXPLAIN FORMAT=JSON \(stmt)"
        case .postgresql:
            explainSQL = "EXPLAIN (FORMAT JSON) \(stmt)"
        }
        Task {
            await executeStatements([explainSQL])
            if let first = results.first {
                visualExplainSummary = ExplainPlanParser.parse(result: first, kind: kind)
                showVisualExplain = visualExplainSummary != nil
            }
        }
    }

    private func triggerRun(selectionOnly: Bool) {
        let source = selectionOnly ? selectedText : sqlText
        let statements = SQLStatementSplitter.split(source)
        guard !statements.isEmpty else { return }
        visualExplainSummary = nil
        runCheckedStatements(statements)
    }

    private var activeResultPair: (raw: QueryResult, filtered: QueryResult)? {
        if let pinnedID = selectedPinnedID,
           let pinned = pinnedResults.first(where: { $0.id == pinnedID }) {
            return (pinned.result, filteredResult(pinned.result))
        }
        guard results.indices.contains(selectedResultIndex) else { return nil }
        let raw = results[selectedResultIndex]
        return (raw, cachedFilteredResult ?? raw)
    }

    private var diffCandidates: [ResultDiffSheet.CandidateResult] {
        var list: [ResultDiffSheet.CandidateResult] = pinnedResults.map {
            ResultDiffSheet.CandidateResult(id: $0.id, title: "Pin: \($0.title)", result: $0.result)
        }
        for (idx, res) in results.enumerated() where !res.columns.isEmpty {
            list.append(ResultDiffSheet.CandidateResult(id: res.id, title: "Set \(idx + 1)", result: res))
        }
        return list
    }

    private func pinCurrentResult(_ result: QueryResult) {
        let title = appState.t("固定 \(pinnedResults.count + 1)", "Pin \(pinnedResults.count + 1)")
        pinnedResults.append(PinnedQueryResult(title: title, result: result))
        persistSession()
    }

    private func openSQLFileFromDisk() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = appState.t("打开 SQL 脚本文件", "Open SQL Script File")
        if panel.runModal() == .OK, let url = panel.url,
           let content = try? String(contentsOf: url, encoding: .utf8) {
            sqlText = content
        }
    }

    private func saveSQLFileToDisk() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "query.sql"
        if panel.runModal() == .OK, let url = panel.url {
            try? sqlText.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func runCheckedStatements(_ statements: [String]) {
        let risk = SQLSafetyAnalyzer.highestRisk(in: statements)
        if risk.requiresConfirmation, let warning = risk.warningMessage {
            appState.dangerPrompt = PendingDangerPrompt(
                statements: statements,
                warning: warning
            ) {
                Task { await executeStatements(statements) }
            }
        } else {
            Task { await executeStatements(statements) }
        }
    }

    private var activeDatabase: String? {
        selectedDatabase ?? database
    }

    private func insertSnippet(_ snippet: String) {
        if sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sqlText = snippet
        } else {
            let sep = sqlText.hasSuffix("\n") ? "\n" : "\n\n"
            sqlText += sep + snippet
        }
    }

    private func persistSession() {
        appState.sqlSessions[consoleID] = SQLConsoleSession(
            sqlText: sqlText,
            database: activeDatabase,
            results: results,
            selectedResultIndex: selectedResultIndex,
            errorMessage: errorMessage,
            statusBanner: statusBanner,
            pinnedResults: pinnedResults
        )
    }

    private func updateFilteredResultCache() {
        selectedCell = nil
        guard results.indices.contains(selectedResultIndex) else {
            cachedFilteredResult = nil
            return
        }
        let source = results[selectedResultIndex]
        cachedFilteredResult = filteredResult(source)
    }

    private func filteredResult(_ source: QueryResult) -> QueryResult {
        let q = resultSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return source }
        let matchedRows = source.rows.filter { row in
            row.contains { $0.displayText.lowercased().contains(q) }
        }
        return QueryResult(
            columns: source.columns,
            rows: matchedRows,
            totalRowCount: Int64(matchedRows.count),
            affectedRows: source.affectedRows,
            executionTimeMs: source.executionTimeMs,
            executedSQL: source.executedSQL,
            sourceTable: source.sourceTable,
            primaryKeyColumns: source.primaryKeyColumns
        )
    }

    private func executeStatements(_ statements: [String]) async {
        guard let conn = appState.connection(for: activeDatabase) else {
            errorMessage = appState.t("当前没有活动的数据库连接。", "No active database connection.")
            return
        }

        isRunning = true
        errorMessage = nil
        selectedCell = nil
        statusBanner = appState.t("正在执行 \(statements.count) 条语句...", "Executing \(statements.count) statement(s)...")
        defer { isRunning = false }

        if appState.activeProfile?.kind == .mysql, let db = activeDatabase, !db.isEmpty {
            _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
        }

        var collected: [QueryResult] = []
        var totalMs: Double = 0
        var didMutateSchema = false

        for stmt in statements {
            do {
                let res = try await conn.execute(sql: stmt)
                collected.append(res)
                totalMs += res.executionTimeMs
                await appState.recordHistory(
                    sql: stmt,
                    durationMs: res.executionTimeMs,
                    succeeded: true,
                    errorMessage: nil,
                    rowCount: res.rows.count
                )
                let upper = stmt.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if upper.hasPrefix("CREATE ") || upper.hasPrefix("DROP ") || upper.hasPrefix("ALTER ") {
                    didMutateSchema = true
                }
            } catch {
                errorMessage = error.localizedDescription
                statusBanner = appState.t("执行出错，已中止", "Stopped due to error")
                await appState.recordHistory(
                    sql: stmt,
                    durationMs: 0,
                    succeeded: false,
                    errorMessage: error.localizedDescription,
                    rowCount: nil
                )
                break
            }
        }

        results = collected
        selectedResultIndex = max(0, collected.count - 1)
        updateFilteredResultCache()
        if errorMessage == nil {
            statusBanner = appState.t(
                String(format: "已执行 %d 条语句（耗时 %.1f ms）", collected.count, totalMs),
                String(format: "Executed %d statement(s) in %.1f ms", collected.count, totalMs)
            )
        }
        persistSession()
        if didMutateSchema {
            await appState.refreshSchema()
        }
    }

    private func exportActiveResult(format: ExportFormat) {
        guard results.indices.contains(selectedResultIndex) else { return }
        let res = filteredResult(results[selectedResultIndex])
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "query_result.\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let content = ResultExporter.export(
                result: res,
                format: format,
                tableName: "query_result",
                dialect: appState.connection(for: activeDatabase)?.dialect
            )
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
