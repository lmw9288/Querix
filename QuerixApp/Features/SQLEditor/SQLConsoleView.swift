import SwiftUI
import AppKit
import QuerixCore

struct SQLConsoleView: View {
    @Environment(AppState.self) private var appState
    let consoleID: UUID
    let database: String?
    let isActive: Bool

    @State private var sqlText: String = ""
    @State private var selectedDatabase: String?
    @State private var hasInitializedStarterSQL: Bool = false
    @State private var selectedText: String = ""
    @State private var cursorOffset: Int = 0
    @State private var findTriggerToken: Int = 0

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
    @State private var historySearchText: String = ""
    @State private var historyOnlyFailed: Bool = false
    @State private var historyOnlySlow: Bool = false
    @State private var searchedHistory: [QueryHistoryItem] = []

    @State private var showSavedQueriesPopover: Bool = false
    @State private var showAIAssistant: Bool = false
    @State private var pinnedResults: [PinnedQueryResult] = []
    @State private var selectedPinnedID: UUID?
    @State private var showChartMode: Bool = false
    @State private var visualExplainSummary: ExplainPlanSummary?
    @State private var showVisualExplain: Bool = true
    @State private var showResultDiffSheet: Bool = false
    @State private var quickLookTarget: (row: Int, col: ColumnMetadata, val: CellValue)?

    // Transaction controls & Bind variables & Inline editing
    @State private var autoCommit: Bool = true
    @State private var inManualTransaction: Bool = false
    @State private var pendingParameterPrompt: ParameterRunRequest?
    @State private var lastParameterValues: [String: String] = [:]
    @State private var isInlineEditEnabled: Bool = false
    @State private var inlinePendingChanges = PendingChangeSet(table: "", schema: nil)
    @State private var isTransposeMode: Bool = false
    @State private var isDocumentTreeMode: Bool = false
    @State private var wasAutoLimited: Bool = false
    @State private var bypassSmartLimitOnce: Bool = false
    @State private var showLocalHistoryPopover: Bool = false
    @State private var showScriptsDrawer: Bool = false
    @State private var scriptFiles: [URL] = []

    private struct ParameterRunRequest: Identifiable {
        let id = UUID()
        let statements: [String]
        let parameters: [SQLParameterDescriptor]
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            HSplitView {
                if showScriptsDrawer {
                    scriptsDrawerPane
                }

                VSplitView {
                    SQLEditorTextView(
                        text: $sqlText,
                        selectedText: $selectedText,
                        cursorOffset: $cursorOffset,
                        autocompleteIdentifiers: appState.allKnownIdentifiers,
                        columnsByTable: appState.cachedColumnsByTable,
                        tableNames: appState.objects.filter { $0.kind == .table || $0.kind == .view }.map(\.name),
                        fontSize: CGFloat(appState.editorFontSize),
                        isActive: isActive,
                        findTriggerToken: findTriggerToken,
                        onRunCurrent: {
                            triggerRunCurrentOrSelection()
                        },
                        onRunAll: {
                            triggerRun(selectionOnly: false)
                        },
                        onRunStatementAtOffset: { offset in
                            if let stmt = SQLFormatter.statementAtCursor(in: sqlText, utf16Offset: offset),
                               !stmt.isEmpty {
                                visualExplainSummary = nil
                                prepareAndExecute(statements: [stmt])
                            }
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
                    autoCommit = saved.autoCommit
                    inManualTransaction = saved.inManualTransaction
                    lastParameterValues = saved.lastParameterValues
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
            refreshScriptFiles()
        }
        .onChange(of: sqlText) { _, _ in persistSession() }
        .onChange(of: selectedDatabase) { _, _ in persistSession() }
        .onChange(of: resultSearchText) { _, _ in updateFilteredResultCache() }
        .onChange(of: selectedResultIndex) { _, _ in updateFilteredResultCache() }
        .onChange(of: autoCommit) { _, _ in persistSession() }
        .onChange(of: inManualTransaction) { _, _ in persistSession() }
        .sheet(isPresented: $showResultDiffSheet) {
            ResultDiffSheet(candidates: diffCandidates)
        }
        .sheet(item: $pendingParameterPrompt) { req in
            ParameterPromptSheet(
                statements: req.statements,
                parameters: req.parameters,
                initialValues: lastParameterValues,
                dialect: appState.connection(for: activeDatabase)?.dialect
            ) { enteredValues, boundStatements in
                lastParameterValues = enteredValues
                persistSession()
                runCheckedStatements(boundStatements)
            }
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
            \(appState.t("-- 按 Cmd+Enter 执行当前语句，支持 :param / {{param}} 绑定参数", "-- Press Cmd+Enter to run current statement; supports :param / {{param}} variables"))
            SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') ORDER BY name;
            """
        case .mysql:
            return """
            \(appState.t("-- 按 Cmd+Enter 执行当前语句", "-- Press Cmd+Enter to run current statement"))
            SHOW TABLES;
            """
        case .postgresql:
            return """
            \(appState.t("-- 按 Cmd+Enter 执行当前语句", "-- Press Cmd+Enter to run current statement"))
            SELECT table_schema, table_name, table_type
            FROM information_schema.tables
            WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
            ORDER BY table_name;
            """
        case .duckdb:
            return """
            \(appState.t("-- DuckDB 查询示例（可直接查询 Parquet/CSV 或内置表）", "-- DuckDB query (supports Parquet/CSV & native tables)"))
            SELECT table_name, estimated_size, column_count FROM duckdb_tables() WHERE NOT internal;
            """
        case .redis:
            return """
            PING
            INFO keyspace
            """
        case .clickhouse:
            return """
            \(appState.t("-- ClickHouse HTTP 查询示例", "-- ClickHouse HTTP query example"))
            SELECT database, name, engine, total_rows, formatReadableSize(total_bytes) AS size
            FROM system.tables
            WHERE database NOT IN ('system', 'INFORMATION_SCHEMA', 'information_schema')
            ORDER BY total_bytes DESC
            LIMIT 100;
            """
        case .mongodb:
            return """
            \(appState.t("-- MongoDB 支持 JSON 命令或 collection.find({}) 语法", "-- MongoDB supports JSON commands or collection.find({}) syntax"))
            {"listCollections": 1}
            """
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if isRunning {
                        Button {
                            Task {
                                await appState.connection(for: activeDatabase)?.cancelCurrentQuery()
                            }
                        } label: {
                            Label(appState.t("停止", "Cancel"), systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(.red)
                    } else {
                        Button {
                            triggerRunCurrentOrSelection()
                        } label: {
                            Label(
                                selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? appState.t("运行 (⌘↩)", "Run (⌘↩)")
                                    : appState.t("运行选中 (⌘↩)", "Selection (⌘↩)"),
                                systemImage: "play.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button {
                            triggerRun(selectionOnly: false)
                        } label: {
                            Image(systemName: "play.rectangle.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help(appState.t("运行脚本全部语句 (⇧⌘↩)", "Run All Statements (⇧⌘↩)"))

                        if appState.activeProfile?.kind != .redis && appState.activeProfile?.kind != .mongodb {
                            Button {
                                triggerExplain()
                            } label: {
                                Label(appState.t("执行计划", "Explain"), systemImage: "gauge.with.dots.needle.33percent")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help(appState.t("查看当前语句执行计划 (EXPLAIN)", "Explain current query execution plan"))
                        }
                    }

                    if appState.activeProfile?.kind != .redis && appState.activeProfile?.kind != .mongodb {
                        Divider().frame(height: 14)

                        Toggle(isOn: $autoCommit) {
                            Text(autoCommit ? "Auto-Commit" : appState.t("手动事务", "Manual Tx"))
                                .font(.caption)
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .tint(autoCommit ? .secondary : .orange)
                        .disabled(appState.isReadOnlyEffective)
                        .help(appState.t("切换自动提交或手动事务模式", "Toggle Auto-Commit vs Manual Transaction"))

                        if !autoCommit || inManualTransaction {
                            HStack(spacing: 4) {
                                if !inManualTransaction {
                                    Button("BEGIN") {
                                        Task { await handleBeginTransaction() }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                } else {
                                    Button("COMMIT") {
                                        Task { await handleCommitTransaction() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.green)
                                    .controlSize(.small)

                                    Button("ROLLBACK") {
                                        Task { await handleRollbackTransaction() }
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.orange)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    Divider().frame(height: 14)

                    Button {
                        sqlText = SQLFormatter.format(sqlText)
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.activeProfile?.kind == .redis)
                    .help(appState.t("格式化 SQL", "Format SQL"))

                    Button {
                        findTriggerToken &+= 1
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("查找与替换 (⌘F)", "Find & Replace (⌘F)"))

                    Menu {
                        Button("SELECT ... WHERE ... LIMIT") {
                            insertSnippet("SELECT *\nFROM table_name\nWHERE condition = :value\nORDER BY id DESC\nLIMIT 100;\n")
                        }
                        Button(appState.t("GROUP BY 与计数", "GROUP BY & COUNT")) {
                            insertSnippet("SELECT column_name, COUNT(*) AS cnt\nFROM table_name\nGROUP BY column_name\nORDER BY cnt DESC\nLIMIT 50;\n")
                        }
                        Button(appState.t("CTE (WITH) 模板", "CTE (WITH) Template")) {
                            insertSnippet("WITH recent_rows AS (\n  SELECT *\n  FROM table_name\n  WHERE created_at >= :start_date\n)\nSELECT * FROM recent_rows LIMIT 100;\n")
                        }
                        Button(appState.t("LEFT JOIN 模板", "LEFT JOIN Template")) {
                            insertSnippet("SELECT a.*, b.*\nFROM table_a a\nLEFT JOIN table_b b ON b.a_id = a.id\nLIMIT 100;\n")
                        }
                        Button(appState.t("跨库联合查询 (@连接名.表名)", "Cross-DB Federated (@conn.table)")) {
                            insertSnippet("-- \(appState.t("支持通过 @连接名.表名 对异构数据库进行跨库 JOIN", "Cross-DB JOIN across saved connections using @conn.table"))\nSELECT a.*, b.*\nFROM @conn_a.orders a\nJOIN @conn_b.users b ON b.id = a.user_id\nLIMIT 100;\n")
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
                            case .duckdb: insertSnippet("SELECT * FROM duckdb_memory();\n")
                            case .redis: insertSnippet("INFO clients\n")
                            case .clickhouse: insertSnippet("SELECT query_id, user, elapsed, read_rows, left(query, 120) AS query FROM system.processes;\n")
                            case .mongodb: insertSnippet("{\"currentOp\": true}\n")
                            }
                        }
                    } label: {
                        Image(systemName: "text.badge.plus")
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .help(appState.t("插入 SQL 模板片段（Tab 展开缩写 sf/selc/agg/lj/cte/ins/upd，⌘/ 切换注释）", "Insert SQL Snippet (Tab expands sf/selc/agg/lj/cte/ins/upd, ⌘/ Toggle Comment)"))

                    Button {
                        appState.showVisualQueryBuilderSheet = true
                    } label: {
                        Image(systemName: "square.grid.2x2")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.activeConnection == nil || appState.activeProfile?.kind == .redis || appState.activeProfile?.kind == .mongodb)
                    .help(appState.t("可视化查询构造器", "Visual Query Builder"))

                    Divider().frame(height: 14)

                    Button {
                        showSavedQueriesPopover.toggle()
                    } label: {
                        Image(systemName: "star")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("收藏查询库", "Saved Queries"))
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

                    Button {
                        showScriptsDrawer.toggle()
                        if showScriptsDrawer {
                            refreshScriptFiles()
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(showScriptsDrawer ? .accentColor : .secondary)
                    .help(appState.t("工作区 .sql 脚本文件夹", "Workspace .sql Scripts Folder"))

                    Button {
                        showLocalHistoryPopover.toggle()
                    } label: {
                        Image(systemName: "clock.badge.checkmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("本地编辑器历史快照", "Local Editor History Snapshots"))
                    .popover(isPresented: $showLocalHistoryPopover, arrowEdge: .bottom) {
                        localHistoryPopover
                    }

                    Button {
                        showHistoryPopover.toggle()
                        if showHistoryPopover {
                            Task { await reloadHistorySearch() }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("全文检索查询历史 (FTS5)", "Full-Text Query History (FTS5)"))
                    .popover(isPresented: $showHistoryPopover, arrowEdge: .bottom) {
                        historyListPopover
                    }

                    Button {
                        appState.showRowUndoSheet = true
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("行级闪回备份与变更单", "Row Undo Snapshots & Change Tickets"))

                    Menu {
                        Button(appState.t("打开本地 .sql 文件...", "Open .sql File...")) {
                            openSQLFileFromDisk()
                        }
                        Button(appState.t("保存为 .sql 文件...", "Save to .sql File...")) {
                            saveSQLFileToDisk()
                        }
                        Divider()
                        Button(appState.t("清空当前编辑器", "Clear Editor"), role: .destructive) {
                            sqlText = ""
                            results = []
                            selectedPinnedID = nil
                            visualExplainSummary = nil
                            selectedCell = nil
                            inlinePendingChanges.clear()
                            isInlineEditEnabled = false
                            resultSearchText = ""
                            errorMessage = nil
                            statusBanner = nil
                            persistSession()
                        }
                    } label: {
                        Image(systemName: "doc")
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .help(appState.t("文件导入/导出与清空", "Open / Save .sql & Clear"))
                }
            }

            Divider().frame(height: 14)

            HStack(spacing: 6) {
                if appState.activeDatabases.count > 1 {
                    Picker("DB", selection: Binding(
                        get: { selectedDatabase ?? appState.activeDatabases.first ?? "" },
                        set: { selectedDatabase = $0 }
                    )) {
                        ForEach(appState.activeDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 130)
                    .help(appState.t("当前 SQL 控制台目标数据库", "Target database for this SQL tab"))
                }

                Button {
                    showAIAssistant.toggle()
                } label: {
                    Label("AI", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(showAIAssistant ? .accentColor : .secondary)
                .help(appState.t("展开/收起 SQL 助手侧栏", "Toggle inline AI SQL Assistant"))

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
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    private var resultsPane: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        appState.showAIAgentPanel = true
                        appState.sendAgentMessage(
                            appState.t(
                                "以下 SQL 执行失败，请诊断原因并给出修复后的 SQL（请附带可执行的 ```sql 代码块）：\n```sql\n\(sqlText)\n```\n错误信息：\(errorMessage)",
                                "This SQL failed. Please diagnose the root cause and provide a fixed ```sql block:\n```sql\n\(sqlText)\n```\nError: \(errorMessage)"
                            ),
                            includeTabContext: true
                        )
                    } label: {
                        Label(appState.t("AI 一键修复", "AI Fix SQL"), systemImage: "wand.and.stars")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if inManualTransaction {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(appState.t("当前处于未提交的手动事务中（记得执行 COMMIT 或 ROLLBACK）", "Manual transaction active — remember to COMMIT or ROLLBACK"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("COMMIT") { Task { await handleCommitTransaction() } }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    Button("ROLLBACK") { Task { await handleRollbackTransaction() } }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .tint(.orange)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.08))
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
                                inlinePendingChanges.clear()
                                isInlineEditEnabled = false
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
                                    isInlineEditEnabled = false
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

            if wasAutoLimited {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.orange)
                    Text(appState.t(
                        "已安全截断前 \(appState.defaultQueryRowLimit) 行以防止大表拖慢内存",
                        "Safe-limited to \(appState.defaultQueryRowLimit) rows to protect memory"
                    ))
                    .font(.caption)
                    Spacer()
                    Button(appState.t("突破限制加载全部", "Load All Rows")) {
                        bypassSmartLimitOnce = true
                        triggerRun(selectionOnly: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
                Divider()
            }

            if let displayedPair = activeResultPair {
                let rawResult = displayedPair.raw
                let filteredRaw = displayedPair.filtered
                let activeResult = isInlineEditEnabled ? filteredRaw : appState.applyMaskingIfNeeded(filteredRaw)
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

                        Button {
                            copyAllQueryResults(activeResult)
                        } label: {
                            Label(appState.t("复制全部", "Copy All"), systemImage: "doc.on.doc")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(activeResult.rows.isEmpty)
                        .help(appState.t("复制当前查询结果的全部行和列（TSV，含列名）", "Copy all rows and columns in the current query result as TSV, including column names"))

                        if rawResult.isEditable && selectedPinnedID == nil && !appState.isReadOnlyEffective {
                            if isInlineEditEnabled && !inlinePendingChanges.isEmpty {
                                Button(appState.t("丢弃 (\(inlinePendingChanges.totalChangeCount))", "Discard (\(inlinePendingChanges.totalChangeCount))")) {
                                    inlinePendingChanges.clear()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button(appState.t("提交修改 (\(inlinePendingChanges.totalChangeCount))", "Commit (\(inlinePendingChanges.totalChangeCount))")) {
                                    Task { await commitInlineResultChanges(for: rawResult) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .controlSize(.mini)
                            }

                            Button {
                                if isInlineEditEnabled {
                                    inlinePendingChanges.clear()
                                    isInlineEditEnabled = false
                                } else {
                                    let schema: String? = (appState.activeProfile?.kind == .mysql) ? activeDatabase : nil
                                    inlinePendingChanges = PendingChangeSet(table: rawResult.sourceTable ?? "", schema: schema)
                                    isInlineEditEnabled = true
                                }
                            } label: {
                                Label(
                                    isInlineEditEnabled ? appState.t("退出行内编辑", "Exit Inline Edit") : appState.t("行内编辑", "Edit Rows"),
                                    systemImage: "pencil"
                                )
                                .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .tint(isInlineEditEnabled ? .orange : .secondary)
                            .controlSize(.mini)
                        }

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
                            isTransposeMode.toggle()
                            if isTransposeMode { isDocumentTreeMode = false }
                        } label: {
                            Label(appState.t("转置", "Transpose"), systemImage: isTransposeMode ? "tablecells" : "arrow.up.arrow.down.square")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .tint(isTransposeMode ? .accentColor : .secondary)
                        .controlSize(.mini)

                        Button {
                            isDocumentTreeMode.toggle()
                            if isDocumentTreeMode { isTransposeMode = false }
                        } label: {
                            Label(appState.t("文档树", "Doc Tree"), systemImage: "curlybraces")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .tint(isDocumentTreeMode ? .purple : .secondary)
                        .controlSize(.mini)

                        Button {
                            let stmt = SQLFormatter.statementAtCursor(in: sqlText, utf16Offset: cursorOffset) ?? sqlText
                            Task {
                                await appState.addDashboardTile(
                                    title: activeDatabase.map { "\($0) Metric" } ?? "SQL Metric",
                                    sql: stmt,
                                    database: activeDatabase
                                )
                            }
                        } label: {
                            Label(appState.t("加入看板", "To Dashboard"), systemImage: "square.grid.2x2.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help(appState.t("将当前指标查询固定到实时监控看板", "Pin metric query to Live Dashboard"))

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
                    } else if isDocumentTreeMode {
                        MongoDocumentTreeView(result: activeResult, language: appState.language)
                    } else if isTransposeMode {
                        TransposeGridView(
                            result: activeResult,
                            language: appState.language,
                            onQuickLook: { rowIdx, colMeta, val in
                                quickLookTarget = (rowIdx, colMeta, val)
                            }
                        )
                    } else {
                        FastDataGridView(
                            result: activeResult,
                            pendingChanges: isInlineEditEnabled ? inlinePendingChanges : nil,
                            sortOrder: nil,
                            isEditable: isInlineEditEnabled && rawResult.isEditable && !appState.isReadOnlyEffective,
                            rowHeight: appState.gridDensity.rowHeight,
                            fontSize: CGFloat(appState.gridFontSize),
                            onSortColumn: nil,
                            onEditCell: isInlineEditEnabled ? { rowIdx, colName, newVal in
                                stageInlineCellEdit(rowIdx: rowIdx, columnName: colName, newValue: newVal, result: activeResult)
                            } : nil,
                            onToggleDeleteRow: isInlineEditEnabled ? { rowIdx in
                                inlinePendingChanges.toggleDelete(rowIndex: rowIdx, keyPairs: keyPairs(rowIdx: rowIdx, result: activeResult))
                            } : nil,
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
                if appState.isMaskingEnabled {
                    Label(appState.t("脱敏已开启", "Masking On"), systemImage: "eye.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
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
            HStack {
                Text(appState.t("查询历史 (FTS5 全文检索)", "Query History (FTS5 Search)"))
                    .font(.headline)
                Spacer()
                Button {
                    let slowItems = searchedHistory.filter { $0.durationMs >= 200 }.prefix(5)
                    let targetItems = slowItems.isEmpty ? Array(searchedHistory.prefix(5)) : Array(slowItems)
                    guard !targetItems.isEmpty else { return }
                    let summary = targetItems.map { "- [\(String(format: "%.1fms", $0.durationMs))] `\($0.sql)`" }.joined(separator: "\n")
                    showHistoryPopover = false
                    appState.showAIAgentPanel = true
                    appState.sendAgentMessage(
                        appState.t(
                            "请帮我对以下近期 SQL 做慢查询体检与复合索引推荐（可调用 explain_query 验证）：\n\(summary)",
                            "Please audit these recent queries for slow performance and recommend composite indexes:\n\(summary)"
                        ),
                        includeTabContext: false
                    )
                } label: {
                    Label(appState.t("慢查询 AI 体检", "AI Slow Audit"), systemImage: "stethoscope")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(searchedHistory.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(appState.t("搜索 SQL 或错误...", "Search SQL or error..."), text: $historySearchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Toggle(appState.t("仅失败", "Failed"), isOn: $historyOnlyFailed)
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(.red)

                Toggle(appState.t("慢 >200ms", "Slow"), isOn: $historyOnlySlow)
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(.orange)
            }
            .padding(.horizontal, 12)
            .onChange(of: historySearchText) { _, _ in Task { await reloadHistorySearch() } }
            .onChange(of: historyOnlyFailed) { _, _ in Task { await reloadHistorySearch() } }
            .onChange(of: historyOnlySlow) { _, _ in Task { await reloadHistorySearch() } }

            Divider()

            if searchedHistory.isEmpty {
                Text(appState.t("未找到匹配的查询历史记录。", "No matching query history entries."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding()
                Spacer()
            } else {
                List(searchedHistory) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(item.succeeded ? .green : .red)
                                .font(.caption)
                            Text(String(format: "%.1f ms", item.durationMs))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(item.durationMs >= 200 ? .orange : .secondary)
                            if let rows = item.rowCount {
                                Text("• \(rows) rows")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.executedAt, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(item.sql)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(2)
                        if let err = item.errorMessage, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        }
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
        .frame(width: 480, height: 380)
    }

    private func reloadHistorySearch() async {
        searchedHistory = await appState.searchHistory(
            query: historySearchText,
            onlyFailed: historyOnlyFailed,
            minDurationMs: historyOnlySlow ? 200.0 : nil
        )
    }

    private func handleBeginTransaction() async {
        guard let conn = appState.connection(for: activeDatabase) else { return }
        do {
            try await conn.beginTransaction()
            inManualTransaction = true
            autoCommit = false
            statusBanner = appState.t("手动事务已开启 (BEGIN)", "Manual transaction started (BEGIN)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleCommitTransaction() async {
        guard let conn = appState.connection(for: activeDatabase) else { return }
        do {
            try await conn.commitTransaction()
            inManualTransaction = false
            statusBanner = appState.t("事务已提交 (COMMIT)", "Transaction committed (COMMIT)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleRollbackTransaction() async {
        guard let conn = appState.connection(for: activeDatabase) else { return }
        do {
            try await conn.rollbackTransaction()
            inManualTransaction = false
            statusBanner = appState.t("事务已回滚 (ROLLBACK)", "Transaction rolled back (ROLLBACK)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func triggerRunCurrentOrSelection() {
        let trimmedSel = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSel.isEmpty {
            triggerRun(selectionOnly: true)
            return
        }
        if appState.activeProfile?.kind == .redis {
            let lines = sqlText
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("--") }
            if !lines.isEmpty {
                prepareAndExecute(statements: lines)
            }
            return
        }
        if let current = SQLFormatter.statementAtCursor(in: sqlText, utf16Offset: cursorOffset) {
            prepareAndExecute(statements: [current])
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
        case .postgresql, .duckdb:
            explainSQL = "EXPLAIN (FORMAT JSON) \(stmt)"
        case .clickhouse:
            explainSQL = "EXPLAIN PLAN \(stmt)"
        case .redis, .mongodb:
            return
        }
        Task {
            bypassSmartLimitOnce = true
            await executeStatements([explainSQL])
            if let first = results.first {
                visualExplainSummary = ExplainPlanParser.parse(result: first, kind: kind)
                showVisualExplain = visualExplainSummary != nil
            }
        }
    }

    private func triggerRun(selectionOnly: Bool) {
        let source = selectionOnly ? selectedText : sqlText
        let statements: [String]
        if appState.activeProfile?.kind == .redis {
            statements = source
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("--") }
        } else {
            statements = SQLStatementSplitter.split(source)
        }
        guard !statements.isEmpty else { return }
        visualExplainSummary = nil
        prepareAndExecute(statements: statements)
    }

    private func prepareAndExecute(statements: [String]) {
        if appState.activeProfile?.kind != .redis {
            let params = SQLParameterEngine.extractParameters(from: statements.joined(separator: ";\n"))
            if !params.isEmpty {
                pendingParameterPrompt = ParameterRunRequest(statements: statements, parameters: params)
                return
            }
        }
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
        appState.requestDangerConfirmationIfNeeded(for: statements) {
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
            pinnedResults: pinnedResults,
            autoCommit: autoCommit,
            inManualTransaction: inManualTransaction,
            lastParameterValues: lastParameterValues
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

    private func copyAllQueryResults(_ result: QueryResult) {
        guard !result.columns.isEmpty, !result.rows.isEmpty else { return }
        let text = ResultExporter.exportTSV(result: result, includeHeaders: true)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        appState.statusMessage = appState.t(
            "已复制查询结果全部 \(result.rows.count) 行（TSV，含列名）",
            "Copied all \(result.rows.count) query-result rows as TSV, including column names"
        )
    }

    private func keyPairs(rowIdx: Int, result: QueryResult) -> [KeyPair] {
        guard rowIdx >= 0 && rowIdx < result.rows.count else { return [] }
        let row = result.rows[rowIdx]
        return result.primaryKeyColumns.compactMap { pk -> KeyPair? in
            guard let colIdx = result.columns.firstIndex(where: { $0.name == pk }), colIdx < row.count else {
                return nil
            }
            return KeyPair(column: pk, value: row[colIdx])
        }
    }

    private func stageInlineCellEdit(rowIdx: Int, columnName: String, newValue: CellValue, result: QueryResult) {
        guard let colIdx = result.columns.firstIndex(where: { $0.name == columnName }),
              rowIdx >= 0, rowIdx < result.rows.count,
              colIdx < result.rows[rowIdx].count else { return }
        inlinePendingChanges.setCellUpdate(
            rowIndex: rowIdx,
            column: columnName,
            newValue: newValue,
            originalValue: result.rows[rowIdx][colIdx],
            keyPairs: keyPairs(rowIdx: rowIdx, result: result)
        )
    }

    private func commitInlineResultChanges(for rawResult: QueryResult) async {
        guard let conn = appState.connection(for: activeDatabase) else { return }
        do {
            let statements = try inlinePendingChanges.buildSQLStatements(dialect: conn.dialect)
            guard !statements.isEmpty else { return }
            _ = try await conn.executeBatch(statements: statements, inTransaction: true)
            await appState.recordHistory(
                sql: statements.joined(separator: "\n"),
                durationMs: 0,
                succeeded: true,
                errorMessage: nil,
                rowCount: statements.count,
                database: activeDatabase
            )
            inlinePendingChanges.clear()
            isInlineEditEnabled = false
            if !rawResult.executedSQL.isEmpty {
                await executeStatements([rawResult.executedSQL])
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeStatements(_ statements: [String]) async {
        guard let conn = appState.connection(for: activeDatabase) else {
            errorMessage = appState.t("当前没有活动的数据库连接。", "No active database connection.")
            return
        }

        isRunning = true
        errorMessage = nil
        wasAutoLimited = false
        selectedCell = nil
        inlinePendingChanges.clear()
        isInlineEditEnabled = false
        let skipLimitThisRun = bypassSmartLimitOnce
        bypassSmartLimitOnce = false
        statusBanner = appState.t("正在执行 \(statements.count) 条语句...", "Executing \(statements.count) statement(s)...")
        defer { isRunning = false }

        await appState.recordSQLLocalHistory(consoleID: consoleID, sqlText: sqlText)

        if appState.activeProfile?.kind == .mysql, let db = activeDatabase, !db.isEmpty {
            _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
        }

        if !autoCommit && !inManualTransaction && appState.activeProfile?.kind != .redis {
            do {
                try await conn.beginTransaction()
                inManualTransaction = true
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }

        var collected: [QueryResult] = []
        var totalMs: Double = 0
        var didMutateSchema = false

        for stmt in statements {
            do {
                let effectiveStmt: String
                if !skipLimitThisRun {
                    let limited = SQLSmartLimitAndTemplates.applyDefaultRowLimitIfNeeded(
                        sql: stmt,
                        defaultLimit: appState.defaultQueryRowLimit,
                        kind: appState.activeProfile?.kind ?? .sqlite
                    )
                    effectiveStmt = limited.sql
                    if limited.wasAutoLimited {
                        wasAutoLimited = true
                    }
                } else {
                    effectiveStmt = stmt
                }

                await appState.captureUndoBackupIfNeeded(database: activeDatabase, sql: effectiveStmt)
                var res: QueryResult
                if FederatedQueryParser.rewrite(sql: stmt).isFederated {
                    res = try await appState.executeFederatedQuery(sql: stmt)
                } else {
                    res = try await conn.execute(sql: effectiveStmt)
                }
                // Enrich single-table SELECT with sourceTable & primaryKeyColumns for inline editing!
                if appState.activeProfile?.kind != .redis,
                   let targetTable = SQLSafetyAnalyzer.extractSingleSelectTargetTable(from: stmt) {
                    let cols = await appState.loadColumnsIfNeeded(database: activeDatabase, table: targetTable)
                    let pks = cols.filter(\.isPrimaryKey).map(\.name)
                    if !pks.isEmpty, pks.allSatisfy({ pk in res.columns.contains(where: { $0.name == pk }) }) {
                        res.sourceTable = targetTable
                        res.primaryKeyColumns = pks
                    }
                }
                let upper = stmt.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if upper == "COMMIT" || upper == "COMMIT;" || upper == "ROLLBACK" || upper == "ROLLBACK;" {
                    inManualTransaction = false
                } else if upper == "BEGIN" || upper == "BEGIN;" || upper.hasPrefix("START TRANSACTION") {
                    inManualTransaction = true
                }

                collected.append(res)
                totalMs += res.executionTimeMs
                await appState.recordHistory(
                    sql: stmt,
                    durationMs: res.executionTimeMs,
                    succeeded: true,
                    errorMessage: nil,
                    rowCount: res.rows.count,
                    database: activeDatabase
                )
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
                    rowCount: nil,
                    database: activeDatabase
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
        let conn = appState.connection(for: activeDatabase)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "query_result.\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let data = ResultExporter.exportData(
                result: res,
                format: format,
                tableName: res.sourceTable ?? "query_result",
                primaryKeys: res.primaryKeyColumns,
                dialect: conn?.dialect,
                kind: appState.activeProfile?.kind ?? .sqlite
            )
            try? data.write(to: url, options: .atomic)
        }
    }

    private var localHistoryPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(appState.t("编辑器本地快照", "Local Editor History"))
                    .font(.headline)
                Spacer()
                Button(appState.t("手动保存快照", "Save Snapshot")) {
                    Task {
                        await appState.recordSQLLocalHistory(
                            consoleID: consoleID,
                            sqlText: sqlText,
                            label: appState.t("手动快照", "Manual")
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            let entries = appState.sqlLocalHistory.filter {
                $0.consoleID == consoleID || $0.connectionID == appState.activeProfile?.id
            }
            if entries.isEmpty {
                Text(appState.t("暂无本地快照。执行 SQL 或点击「手动保存快照」后将自动留存版本。", "No local snapshots yet. Snapshots are saved automatically when executing SQL."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                List(entries.prefix(30)) { item in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14))
                                    .clipShape(Capsule())
                                Text(item.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.sqlText)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(appState.t("恢复", "Restore")) {
                            sqlText = item.sqlText
                            showLocalHistoryPopover = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 440, height: 340)
    }

    private var scriptsDrawerPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .foregroundStyle(Color.accentColor)
                Text(appState.t("SQL 脚本库", "SQL Scripts"))
                    .font(.caption.weight(.semibold))
                Spacer()
                Button {
                    chooseScriptsFolder()
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                .help(appState.t("选择本地脚本文件夹...", "Choose Local Scripts Folder..."))

                Button {
                    refreshScriptFiles()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(appState.t("刷新目录", "Refresh Folder"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if let path = appState.workspaceScriptsFolderPath {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                Divider()

                if scriptFiles.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Text(appState.t("此文件夹下暂无 .sql 文件", "No .sql files found in folder"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    List(scriptFiles, id: \.self) { fileURL in
                        Button {
                            if let content = try? String(contentsOf: fileURL, encoding: .utf8) {
                                sqlText = content
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(fileURL.lastPathComponent)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Text(appState.t("挂载本地 .sql 脚本目录，便于一键切换团队常用脚本。", "Mount a local .sql folder to browse team scripts."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    Button(appState.t("选择文件夹...", "Choose Folder...")) {
                        chooseScriptsFolder()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 190, idealWidth: 220, maxWidth: 280)
    }

    private func chooseScriptsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = appState.t("选择本地 SQL 脚本文件夹", "Choose Local SQL Scripts Folder")
        if panel.runModal() == .OK, let url = panel.url {
            appState.setWorkspaceScriptsFolder(url.path)
            refreshScriptFiles()
        }
    }

    private func refreshScriptFiles() {
        guard let folderPath = appState.workspaceScriptsFolderPath else {
            scriptFiles = []
            return
        }
        let folderURL = URL(fileURLWithPath: folderPath)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            scriptFiles = []
            return
        }
        scriptFiles = items
            .filter { $0.pathExtension.lowercased() == "sql" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }
}
