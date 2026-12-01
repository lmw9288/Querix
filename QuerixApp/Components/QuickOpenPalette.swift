import SwiftUI
import QuerixCore

struct QuickOpenPalette: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var catalog: [IndexedPaletteItem] = []
    @State private var visibleItems: [PaletteItem] = []
    @FocusState private var isSearchFocused: Bool

    private enum ActionTarget {
        case openTableData(database: String?, name: String)
        case openTableStructure(database: String?, name: String)
        case openTableMetadata(database: String?)
        case toggleAIAgent
        case newSQLConsole
        case erDiagram
        case viewLogs
        case toggleReadOnly
        case createTable
        case importData
        case schemaDiff
        case serverMonitor
        case appearanceSettings
        case connectionTransfer
        case dataMasking
        case auditLog
        case databaseDump
        case rowUndo
        case schemaLinter
        case visualQueryBuilder
        case mcpSetup
        case dataDiff
        case newNotebook
        case openDashboard
        case redisBrowser
        case semanticGlossary
    }

    private struct PaletteItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let target: ActionTarget
    }

    private struct IndexedPaletteItem: Identifiable {
        let item: PaletteItem
        let normalizedTitle: String
        let searchableText: String
        let isCommand: Bool

        var id: String { item.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    appState.t("跳转到表、视图或命令...（输入 > 搜索命令）", "Jump to table, view, or command... (type > for commands)"),
                    text: $query
                )
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .onSubmit {
                        executeSelected()
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(14)

            Divider()

            if visibleItems.isEmpty {
                ContentUnavailableView(
                    query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
                        ? appState.t("没有匹配的命令", "No Matching Commands")
                        : appState.t("没有匹配的数据表或命令", "No Matching Tables or Commands"),
                    systemImage: "magnifyingglass"
                )
                    .frame(height: 240)
            } else {
                ScrollViewReader { proxy in
                    List(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .foregroundStyle(index == selectedIndex ? Color.accentColor : .secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if index == selectedIndex {
                                Text("↩")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(index == selectedIndex ? Color.accentColor.opacity(0.14) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        .id(item.id)
                        .onTapGesture {
                            execute(item)
                        }
                    }
                    .listStyle(.plain)
                    .onChange(of: selectedIndex) { _, newIdx in
                        if visibleItems.indices.contains(newIdx) {
                            proxy.scrollTo(visibleItems[newIdx].id, anchor: .center)
                        }
                    }
                    .onChange(of: visibleItems.first?.id) { _, firstID in
                        if let firstID {
                            proxy.scrollTo(firstID, anchor: .top)
                        }
                    }
                }
                .frame(height: 300)
            }
        }
        .frame(width: 520)
        .onAppear {
            rebuildCatalog()
            isSearchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
            updateVisibleItems()
        }
        .onChange(of: appState.schemaRevision) { _, _ in
            rebuildCatalog()
        }
        .onChange(of: appState.activeProfile) { _, _ in
            rebuildCatalog()
        }
        .onChange(of: appState.activeDatabases) { _, _ in
            rebuildCatalog()
        }
        .onChange(of: appState.language) { _, _ in
            rebuildCatalog()
        }
        .onKeyPress(.downArrow) {
            if !visibleItems.isEmpty {
                selectedIndex = min(visibleItems.count - 1, selectedIndex + 1)
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !visibleItems.isEmpty {
                selectedIndex = max(0, selectedIndex - 1)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func rebuildCatalog() {
        var list: [PaletteItem] = []

        if appState.activeConnection != nil {
            let dbList: [String?] = appState.activeDatabases.isEmpty ? [nil] : appState.activeDatabases.map { Optional($0) }
            let multiDB = appState.activeDatabases.count > 1

            for db in dbList {
                let objs = db.flatMap { appState.objectsByDatabase[$0] } ?? appState.objects
                let prefix = (multiDB && db != nil) ? "\(db!)." : ""
                for obj in objs where obj.kind == .table || obj.kind == .view {
                    list.append(
                        PaletteItem(
                            id: "data.\(db ?? "default").\(obj.id)",
                            title: "\(prefix)\(obj.name)",
                            subtitle: obj.kind == .table ? appState.t("打开数据表", "Open Table Data") : appState.t("打开视图数据", "Open View Data"),
                            icon: obj.kind == .table ? "tablecells" : "eye",
                            target: .openTableData(database: db, name: obj.name)
                        )
                    )
                }
                for obj in objs where obj.kind == .table {
                    list.append(
                        PaletteItem(
                            id: "struct.\(db ?? "default").\(obj.id)",
                            title: appState.t("\(prefix)\(obj.name) — 结构与 DDL", "\(prefix)\(obj.name) — Structure & DDL"),
                            subtitle: appState.t("查看列定义、索引、外键及 ALTER TABLE", "Inspect columns, indexes, foreign keys, ALTER TABLE"),
                            icon: "list.bullet.rectangle",
                            target: .openTableStructure(database: db, name: obj.name)
                        )
                    )
                }
            }
            list.append(
                PaletteItem(
                    id: "cmd.table_metadata",
                    title: appState.t("打开表元数据概览", "Open Table Metadata List"),
                    subtitle: appState.t("查看全部数据表的行数、引擎、大小、列数与注释", "View rows, engine, size, columns, and comments for all tables"),
                    icon: "list.bullet.below.rectangle",
                    target: .openTableMetadata(database: nil)
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.ai_agent",
                    title: appState.showAIAgentPanel ? appState.t("隐藏 AI 智能体面板", "Hide AI Agent Panel") : appState.t("打开 AI 智能体面板", "Open AI Agent Panel"),
                    subtitle: appState.t("自主 SQL 与数据库分析智能体 (⌘I)", "Autonomous SQL & Schema Agent (⌘I)"),
                    icon: "sparkles",
                    target: .toggleAIAgent
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.new_sql",
                    title: appState.t("新建 SQL 查询标签页", "New SQL Query Tab"),
                    subtitle: appState.t("命令 (⌘T)", "Command (⌘T)"),
                    icon: "terminal",
                    target: .newSQLConsole
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.er",
                    title: appState.t("打开 ER 关系图", "Open ER Relationship Diagram"),
                    subtitle: appState.t("命令", "Command"),
                    icon: "point.3.connected.trianglepath.dotted",
                    target: .erDiagram
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.ro",
                    title: appState.isReadOnlyEffective ? appState.t("解锁读写模式", "Unlock Read-Write Mode") : appState.t("锁定只读模式", "Lock Read-Only Mode"),
                    subtitle: appState.t("命令", "Command"),
                    icon: appState.isReadOnlyEffective ? "lock.open" : "lock.fill",
                    target: .toggleReadOnly
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.create_table",
                    title: appState.t("可视化新建数据表", "Create New Table"),
                    subtitle: appState.t("表结构设计器", "Table Designer"),
                    icon: "tablecells.badge.ellipsis",
                    target: .createTable
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.import_data",
                    title: appState.t("导入 CSV / JSON 数据", "Import CSV / JSON Data"),
                    subtitle: appState.t("批量事务导入", "Data Import Wizard"),
                    icon: "square.and.arrow.down",
                    target: .importData
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.schema_diff",
                    title: appState.t("库表结构对比 (Schema Diff)", "Schema Diff & Migration SQL"),
                    subtitle: appState.t("结构比对", "Structure Diff"),
                    icon: "arrow.left.arrow.right",
                    target: .schemaDiff
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.server_monitor",
                    title: appState.t("服务器活动与数据库维护", "Server Activity & Maintenance"),
                    subtitle: appState.t("进程监控 / VACUUM", "Process Monitor / Maintenance"),
                    icon: "waveform.path.ecg",
                    target: .serverMonitor
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.database_dump",
                    title: appState.t("数据库备份导出 (.sql) 与跨库迁移", "Backup Dump (.sql) & Cross-DB Migrate"),
                    subtitle: appState.t("备份与迁移", "Backup & Migrate"),
                    icon: "externaldrive.badge.timemachine",
                    target: .databaseDump
                )
            )
        }

        list.append(
            PaletteItem(
                id: "cmd.data_masking",
                title: appState.t("敏感字段脱敏规则设置", "Sensitive Column Masking Rules"),
                subtitle: appState.t("安全护栏", "Security"),
                icon: "eye.slash",
                target: .dataMasking
            )
        )
        list.append(
            PaletteItem(
                id: "cmd.audit_log",
                title: appState.t("查看写操作审计流水", "View Write Operation Audit Log"),
                subtitle: appState.t("安全护栏", "Security"),
                icon: "list.bullet.clipboard",
                target: .auditLog
            )
        )

        list.append(
            PaletteItem(
                id: "cmd.row_undo",
                title: appState.t("行级闪回备份与变更单", "Row Undo Snapshots & Change Tickets"),
                subtitle: appState.t("安全护栏", "Security"),
                icon: "clock.arrow.2.circlepath",
                target: .rowUndo
            )
        )
        if appState.activeConnection != nil {
            list.append(
                PaletteItem(
                    id: "cmd.schema_linter",
                    title: appState.t("结构巡检与索引建议", "Schema Linter & Index Advisor"),
                    subtitle: appState.t("性能与规范", "Performance"),
                    icon: "checkmark.shield",
                    target: .schemaLinter
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.visual_query_builder",
                    title: appState.t("可视化查询构造器", "Visual Query Builder"),
                    subtitle: appState.t("SQL 工程", "SQL Engineering"),
                    icon: "square.grid.2x2",
                    target: .visualQueryBuilder
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.data_diff",
                    title: appState.t("表数据逐行对比与同步 (Data Diff)", "Table Data Diff & Sync"),
                    subtitle: appState.t("数据对比", "Data Diff"),
                    icon: "arrow.left.arrow.right.square",
                    target: .dataDiff
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.new_notebook",
                    title: appState.t("新建 SQL Runbook 笔记本", "New SQL Notebook Runbook"),
                    subtitle: appState.t("分析笔记本", "Runbook"),
                    icon: "book.pages",
                    target: .newNotebook
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.open_dashboard",
                    title: appState.t("打开实时监控看板", "Open Live Metrics Dashboard"),
                    subtitle: appState.t("监控指标", "Dashboard"),
                    icon: "square.grid.2x2.fill",
                    target: .openDashboard
                )
            )
            if appState.activeProfile?.kind == .redis {
                list.append(
                    PaletteItem(
                        id: "cmd.redis_browser",
                        title: appState.t("打开 Redis 键值浏览器", "Open Redis Key Browser"),
                        subtitle: "Redis",
                        icon: "square.stack.3d.up",
                        target: .redisBrowser
                    )
                )
            }
        }
        list.append(
            PaletteItem(
                id: "cmd.semantic_glossary",
                title: appState.t("业务语义词典与 AI Few-Shot", "Semantic Glossary & Few-Shot"),
                subtitle: appState.t("AI 增强", "AI Context"),
                icon: "text.book.closed",
                target: .semanticGlossary
            )
        )
        list.append(
            PaletteItem(
                id: "cmd.mcp_setup",
                title: appState.t("MCP Server 配置指南", "MCP Server Setup"),
                subtitle: appState.t("AI 集成", "AI Integration"),
                icon: "cable.connector",
                target: .mcpSetup
            )
        )

        list.append(
            PaletteItem(
                id: "cmd.appearance",
                title: appState.t("外观、主题与字号设置", "Appearance & Typography Settings"),
                subtitle: appState.t("设置", "Settings"),
                icon: "paintbrush",
                target: .appearanceSettings
            )
        )
        list.append(
            PaletteItem(
                id: "cmd.transfer",
                title: appState.t("批量导入 / 导出连接配置", "Import / Export Connections"),
                subtitle: appState.t("连接管理", "Connections"),
                icon: "arrow.up.arrow.down.circle",
                target: .connectionTransfer
            )
        )

        list.append(
            PaletteItem(
                id: "cmd.logs",
                title: appState.t("查看应用日志", "View Application Logs"),
                subtitle: appState.t("命令 (⇧⌘L)", "Command (⇧⌘L)"),
                icon: "doc.text.magnifyingglass",
                target: .viewLogs
            )
        )

        catalog = list.map { item in
            let title = normalizeForSearch(item.title)
            let subtitle = normalizeForSearch(item.subtitle)
            return IndexedPaletteItem(
                item: item,
                normalizedTitle: title,
                searchableText: "\(title) \(subtitle)",
                isCommand: item.id.hasPrefix("cmd.")
            )
        }
        selectedIndex = 0
        updateVisibleItems()
    }

    private func updateVisibleItems() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandOnly = trimmed.hasPrefix(">")
        let searchText = commandOnly
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        let normalizedQuery = normalizeForSearch(searchText)
        let terms = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)

        if terms.isEmpty {
            visibleItems = Array(
                catalog.lazy
                    .filter { !commandOnly || $0.isCommand }
                    .prefix(40)
                    .map(\.item)
            )
            return
        }

        var matches: [(score: Int, order: Int, item: PaletteItem)] = []
        matches.reserveCapacity(min(catalog.count, 128))
        for (order, entry) in catalog.enumerated() {
            guard (!commandOnly || entry.isCommand),
                  terms.allSatisfy({ entry.searchableText.contains($0) }) else {
                continue
            }

            let score: Int
            if entry.normalizedTitle == normalizedQuery {
                score = 0
            } else if entry.normalizedTitle.hasPrefix(normalizedQuery) {
                score = 1
            } else if entry.normalizedTitle.contains(normalizedQuery) {
                score = 2
            } else if terms.allSatisfy({ entry.normalizedTitle.contains($0) }) {
                score = 3
            } else {
                score = 4
            }
            matches.append((score, order, entry.item))
        }
        matches.sort {
            $0.score == $1.score ? $0.order < $1.order : $0.score < $1.score
        }
        visibleItems = matches.prefix(40).map(\.item)
    }

    private func normalizeForSearch(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func executeSelected() {
        guard visibleItems.indices.contains(selectedIndex) else { return }
        execute(visibleItems[selectedIndex])
    }

    private func execute(_ item: PaletteItem) {
        dismiss()
        switch item.target {
        case .openTableData(let db, let name):
            appState.openTableData(name, database: db)
        case .openTableStructure(let db, let name):
            appState.openTableStructure(name, database: db)
        case .openTableMetadata(let db):
            appState.openTableMetadataList(database: db)
        case .toggleAIAgent:
            appState.showAIAgentPanel.toggle()
        case .newSQLConsole:
            appState.openNewSQLConsole()
        case .erDiagram:
            appState.openERDiagram()
        case .viewLogs:
            appState.showLogViewerSheet = true
        case .toggleReadOnly:
            Task { await appState.toggleReadOnlyForActiveConnection() }
        case .createTable:
            appState.showCreateTableSheet = true
        case .importData:
            appState.showDataImportSheet = true
        case .schemaDiff:
            appState.showSchemaDiffSheet = true
        case .serverMonitor:
            appState.showServerMonitorSheet = true
        case .appearanceSettings:
            appState.showAppearanceSheet = true
        case .connectionTransfer:
            appState.showConnectionTransferSheet = true
        case .dataMasking:
            appState.showDataMaskingSheet = true
        case .auditLog:
            appState.showAuditLogSheet = true
        case .databaseDump:
            appState.showDatabaseDumpSheet = true
        case .rowUndo:
            appState.showRowUndoSheet = true
        case .schemaLinter:
            appState.showSchemaLinterSheet = true
        case .visualQueryBuilder:
            appState.showVisualQueryBuilderSheet = true
        case .mcpSetup:
            appState.showMCPSetupSheet = true
        case .dataDiff:
            appState.showDataDiffSheet = true
        case .newNotebook:
            appState.openNewNotebook()
        case .openDashboard:
            appState.openDashboard()
        case .redisBrowser:
            appState.openRedisBrowser()
        case .semanticGlossary:
            appState.showSemanticGlossarySheet = true
        }
    }
}
