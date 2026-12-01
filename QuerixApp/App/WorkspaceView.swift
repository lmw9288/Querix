import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuerixCore

struct WorkspaceView: View {
    @Environment(AppState.self) private var appState
    @State private var mountedTabIDs: [UUID] = []

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView {
            SchemaSidebarView()
        } detail: {
            VStack(spacing: 0) {
                if let profile = appState.activeProfile, profile.environment == .production {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                        Text(appState.t("生产环境 — \(profile.name)", "PRODUCTION ENVIRONMENT — \(profile.name)"))
                            .font(.caption.weight(.bold))
                        Spacer()
                        Text(profile.isReadOnly ? appState.t("只读已锁定", "Read-Only Locked") : appState.t("可读写模式", "Read-Write Active"))
                            .font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.16))
                    .foregroundStyle(.red)
                    Divider()
                }

                if let errorMessage = appState.errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.callout)
                        Spacer()
                        Button(appState.t("忽略", "Dismiss")) {
                            appState.errorMessage = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.08))
                    Divider()
                }

                if appState.activeConnection == nil {
                    welcomeView
                } else {
                    HSplitView {
                        VStack(spacing: 0) {
                            tabBar
                            Divider()
                            activeTabContent
                            Divider()
                            workspaceStatusBar
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if appState.showAIAgentPanel {
                            AIAgentView()
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Label(appState.t("新建连接", "New Connection"), systemImage: "plus.circle")
                }
                .help(appState.t("新建连接 (⌘N)", "New Connection (⌘N)"))

                Menu {
                    Section(appState.t("开发与分析", "Engineering & Analysis")) {
                        if appState.activeConnection != nil {
                            Button(appState.t("SQL Runbook 笔记本...", "New SQL Notebook Runbook...")) {
                                appState.openNewNotebook()
                            }
                            Button(appState.t("实时业务监控看板...", "Live Metrics Dashboard...")) {
                                appState.openDashboard()
                            }
                            if appState.activeProfile?.kind == .redis {
                                Button(appState.t("Redis 键值浏览器...", "Redis Key Browser...")) {
                                    appState.openRedisBrowser()
                                }
                            }
                            Divider()
                            Button(appState.t("可视化查询构造器...", "Visual Query Builder...")) {
                                appState.showVisualQueryBuilderSheet = true
                            }
                            Button(appState.t("结构巡检与索引建议...", "Schema Linter & Index Advisor...")) {
                                appState.showSchemaLinterSheet = true
                            }
                            Button(appState.t("库表结构对比 (Schema Diff)...", "Schema Diff...")) {
                                appState.showSchemaDiffSheet = true
                            }
                            Button(appState.t("表数据逐行对比与同步 (Data Diff)...", "Table Data Diff & Sync...")) {
                                appState.showDataDiffSheet = true
                            }
                            Button(appState.t("服务器实时监控与维护...", "Server Monitor & Maintenance...")) {
                                appState.showServerMonitorSheet = true
                            }
                            Button(appState.t("备份导出与跨库迁移...", "Backup Dump & Migrate...")) {
                                appState.showDatabaseDumpSheet = true
                            }
                        } else {
                            Text(appState.t("连接数据库后可用库内工具", "Connect to a database for schema tools"))
                        }
                    }

                    Section(appState.t("AI 语义与增强", "AI Semantic Context")) {
                        Button(appState.t("业务语义词典与 Few-Shot...", "Semantic Glossary & Few-Shot...")) {
                            appState.showSemanticGlossarySheet = true
                        }
                    }

                    Section(appState.t("安全与回溯", "Safety & Governance")) {
                        Button(appState.t("行级闪回备份与变更单...", "Row Undo & Change Tickets...")) {
                            appState.showRowUndoSheet = true
                        }
                        Button(appState.t("写操作审计流水...", "Write Audit Log...")) {
                            appState.showAuditLogSheet = true
                        }
                        Button(appState.t("敏感字段脱敏规则...", "Data Masking Rules...")) {
                            appState.showDataMaskingSheet = true
                        }
                    }

                    Section(appState.t("集成与诊断", "Integrations & Diagnostics")) {
                        Button(appState.t("MCP Server 配置指南...", "MCP Server Setup...")) {
                            appState.showMCPSetupSheet = true
                        }
                        Button(appState.t("查看应用日志 (⇧⌘L)...", "Application Logs (⇧⌘L)...")) {
                            appState.showLogViewerSheet = true
                        }
                    }
                } label: {
                    Label(appState.t("工具", "Tools"), systemImage: "wrench.and.screwdriver")
                }
                .help(appState.t("SQL 构造器、结构巡检、安全审计与 MCP 工具", "Query Builder, Schema Linter, Safety & MCP Tools"))

                Menu {
                    Section(appState.t("界面语言", "Language")) {
                        ForEach(AppLanguage.allCases) { lang in
                            Button {
                                appState.setLanguage(lang)
                            } label: {
                                HStack {
                                    Text(lang.displayName)
                                    if appState.language == lang {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Section(appState.t("外观主题", "Theme Mode")) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Button {
                                appState.setThemeMode(mode)
                            } label: {
                                HStack {
                                    Text(mode.title(for: appState.language))
                                    if appState.themeMode == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button(appState.t("外观、字号与安全阈值设置...", "Appearance, Typography & Safety...")) {
                        appState.showAppearanceSheet = true
                    }
                } label: {
                    Label(appState.language == .zhHans ? "中文" : "EN", systemImage: "globe")
                }
                .help(appState.t("切换语言、主题与全局设置", "Language, Theme & Preferences"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if let profile = appState.activeProfile {
                    Button {
                        Task { await appState.toggleReadOnlyForActiveConnection() }
                    } label: {
                        Label(
                            profile.isReadOnly ? appState.t("只读", "Read-Only") : appState.t("可读写", "Read-Write"),
                            systemImage: profile.isReadOnly ? "lock.fill" : "lock.open"
                        )
                    }
                    .tint(profile.isReadOnly ? .orange : .secondary)
                    .help(appState.t("切换只读安全锁", "Toggle Read-Only Lock"))

                    Button {
                        appState.showQuickOpenPalette = true
                    } label: {
                        Label(appState.t("快速跳转", "Quick Open"), systemImage: "magnifyingglass")
                    }
                    .help(appState.t("快速跳转到表或命令 (⌘P)", "Quick Jump to Table or Command (⌘P)"))

                    Button {
                        appState.openNewSQLConsole()
                    } label: {
                        Label(appState.t("新建 SQL", "New SQL"), systemImage: "terminal")
                    }
                    .keyboardShortcut("t", modifiers: .command)
                    .help(appState.t("新建 SQL 控制台 (⌘T)", "New SQL Console (⌘T)"))

                    Button {
                        appState.showAIAgentPanel.toggle()
                    } label: {
                        Label("AI Agent", systemImage: "sparkles")
                    }
                    .tint(appState.showAIAgentPanel ? .accentColor : .secondary)
                    .help(appState.t("显示/隐藏 AI Agent 面板 (⌘I)", "Toggle Autonomous AI Agent Panel (⌘I)"))

                    Menu {
                        Button(appState.t("表元数据列表", "Tables Metadata")) {
                            appState.openTableMetadataList()
                        }
                        Button(appState.t("打开 ER 关系图", "Open ER Diagram")) {
                            appState.openERDiagram()
                        }
                        Button(appState.t("新建 SQL Runbook 笔记本", "New SQL Notebook Runbook")) {
                            appState.openNewNotebook()
                        }
                        Button(appState.t("打开实时监控看板", "Open Live Dashboard")) {
                            appState.openDashboard()
                        }
                        if profile.kind == .redis {
                            Button(appState.t("打开 Redis 键值浏览器", "Open Redis Key Browser")) {
                                appState.openRedisBrowser()
                            }
                        }
                        Divider()
                        Button(appState.t("编辑当前连接与挂载库...", "Edit Connection & Databases...")) {
                            appState.editingProfile = profile
                            appState.showConnectionSheet = true
                        }
                        Button(appState.t("断开当前连接", "Disconnect"), role: .destructive) {
                            Task { await appState.disconnect() }
                        }
                    } label: {
                        Label(appState.t("视图与连接", "Views & Connection"), systemImage: "ellipsis.circle")
                    }
                    .help(appState.t("表元数据、ER 关系图、编辑或断开连接", "Metadata, ER Diagram, Edit or Disconnect"))
                }
            }
        }
        .sheet(isPresented: $state.showConnectionSheet, onDismiss: {
            appState.draftConnectionGroupName = nil
        }) {
            ConnectionSheet(
                existingProfile: appState.editingProfile,
                initialGroupName: appState.draftConnectionGroupName
            )
        }
        .sheet(isPresented: $state.showConnectionOrganizerSheet) {
            ConnectionOrganizationSheet()
        }
        .sheet(isPresented: $state.showConnectionTransferSheet) {
            ConnectionTransferSheet()
        }
        .sheet(isPresented: $state.showCreateTableSheet) {
            CreateTableSheet()
        }
        .sheet(isPresented: $state.showDataImportSheet) {
            DataImportSheet()
        }
        .sheet(isPresented: $state.showSchemaDiffSheet) {
            SchemaDiffSheet()
        }
        .sheet(isPresented: $state.showServerMonitorSheet) {
            ServerMonitorSheet()
        }
        .sheet(isPresented: $state.showAppearanceSheet) {
            AppearanceSettingsSheet()
        }
        .sheet(isPresented: $state.showDataMaskingSheet) {
            DataMaskingSheet()
        }
        .sheet(isPresented: $state.showAuditLogSheet) {
            AuditLogSheet()
        }
        .sheet(isPresented: $state.showDatabaseDumpSheet) {
            DatabaseDumpSheet()
        }
        .sheet(isPresented: $state.showRowUndoSheet) {
            RowUndoSheet()
        }
        .sheet(isPresented: $state.showSchemaLinterSheet) {
            SchemaLinterSheet()
        }
        .sheet(isPresented: $state.showVisualQueryBuilderSheet) {
            VisualQueryBuilderSheet()
        }
        .sheet(isPresented: $state.showMCPSetupSheet) {
            MCPSetupSheet()
        }
        .sheet(isPresented: $state.showDataDiffSheet) {
            DataDiffSheet()
        }
        .sheet(isPresented: $state.showSemanticGlossarySheet) {
            SemanticGlossarySheet()
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await loadDroppedFileURL(from: provider) {
                        urls.append(url)
                    }
                }
                if !urls.isEmpty {
                    await appState.handleDroppedDataFiles(urls)
                }
            }
            return true
        }
        .sheet(item: $state.mockDataTarget) { target in
            MockDataGeneratorSheet(database: target.database, tableName: target.tableName)
        }
        .sheet(item: $state.objectDefinitionTarget) { target in
            ObjectDefinitionSheet(target: target)
        }
        .preferredColorScheme(resolvedColorScheme)
        .sheet(isPresented: $state.showLogViewerSheet) {
            LogViewerSheet()
        }
        .sheet(isPresented: $state.showQuickOpenPalette) {
            QuickOpenPalette()
        }
        .sheet(item: $state.dangerPrompt) { prompt in
            DangerConfirmationSheet(prompt: prompt) {
                appState.dangerPrompt = nil
            }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(appState.tabs) { tab in
                    let isSelected = appState.selectedTabID == tab.id
                    let dirtyCount = appState.pendingChangeCountsByTab[tab.id] ?? 0
                    HStack(spacing: 6) {
                        Image(systemName: tab.iconName)
                            .font(.caption)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        Text(tab.displayTitle(
                            showDatabasePrefix: appState.activeDatabases.count > 1,
                            selectedDatabase: appState.selectedSidebarDatabase ?? appState.activeDatabases.first,
                            language: appState.language
                        ))
                            .font(.callout.weight(isSelected ? .medium : .regular))
                            .lineLimit(1)
                        if dirtyCount > 0 {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                                .help(appState.t("\(dirtyCount) 项待提交变更", "\(dirtyCount) pending change(s)"))
                        }
                        Button {
                            appState.closeTab(tab.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor).opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        appState.selectedTabID = tab.id
                    }
                    .contextMenu {
                        if case .sqlConsole = tab {
                            Button(appState.t("复制 SQL 页签", "Duplicate SQL Tab")) {
                                appState.duplicateSQLTab(tab.id)
                            }
                            Divider()
                        }
                        Button(appState.t("关闭页签", "Close Tab")) {
                            appState.closeTab(tab.id)
                        }
                        Button(appState.t("关闭其他页签", "Close Other Tabs")) {
                            appState.closeOtherTabs(keeping: tab.id)
                        }
                        .disabled(appState.tabs.count <= 1)
                        Button(appState.t("关闭右侧页签", "Close Tabs to the Right")) {
                            appState.closeTabsToRight(of: tab.id)
                        }
                        .disabled(appState.tabs.last?.id == tab.id)
                        Divider()
                        Button(appState.t("关闭全部页签", "Close All Tabs")) {
                            appState.closeAllTabs()
                        }
                    }
                }

                Button {
                    appState.openNewSQLConsole()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(appState.t("新建 SQL 页签 (⌘T)", "New SQL Tab (⌘T)"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var workspaceStatusBar: some View {
        let tableCount = appState.objects.filter { $0.kind == .table }.count
        let viewCount = appState.objects.filter { $0.kind == .view }.count
        let redisKeyCount = appState.redisKeyCountsByDatabase.values.reduce(Int64.zero, +)
        let hasCompleteRedisKeyCounts = appState.activeProfile?.kind == .redis
            && appState.activeDatabases.allSatisfy { appState.redisKeyCountsByDatabase[$0] != nil }
        return HStack(spacing: 12) {
            if let profile = appState.activeProfile {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    EnvironmentBadge(environment: profile.environment, language: appState.language)
                    Text("\(profile.kind.displayName) · \(profile.name)")
                        .font(.caption.weight(.medium))
                }

                if !appState.activeDatabases.isEmpty {
                    Text(appState.t("\(appState.activeDatabases.count) 个库", "\(appState.activeDatabases.count) DB(s)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if profile.kind == .redis {
                    Text(hasCompleteRedisKeyCounts
                         ? appState.t("\(redisKeyCount) 个 Key", "\(redisKeyCount) keys")
                         : appState.t("统计 Key 中…", "Counting keys…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(appState.t("\(tableCount) 表 · \(viewCount) 视图", "\(tableCount) tables · \(viewCount) views"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let status = appState.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(appState.t("⌘P 跳转 · ⌘T 新SQL · ⌘I AI Agent · ⌘S 提交", "⌘P Quick Open · ⌘T New SQL · ⌘I AI Agent · ⌘S Commit"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var activeTabContent: some View {
        let selectedID = appState.selectedTabID
        let mountedTabs = appState.tabs.filter { tab in
            tab.id == selectedID || mountedTabIDs.contains(tab.id)
        }

        return ZStack {
            ForEach(mountedTabs) { tab in
                tabContent(for: tab, isActive: tab.id == selectedID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(tab.id == selectedID ? 1 : 0)
                    .allowsHitTesting(tab.id == selectedID)
                    .disabled(tab.id != selectedID)
                    .accessibilityHidden(tab.id != selectedID)
                    .zIndex(tab.id == selectedID ? 1 : 0)
            }

            if selectedID == nil || !appState.tabs.contains(where: { $0.id == selectedID }) {
                ContentUnavailableView {
                    Label(appState.t("选择数据表或打开 SQL 控制台", "Select a Table or Open a Query Console"), systemImage: "cylinder.split.1x2")
                } actions: {
                    Button(appState.t("新建 SQL 控制台", "New SQL Console")) {
                        appState.openNewSQLConsole()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            retainTab(appState.selectedTabID)
        }
        .onChange(of: appState.selectedTabID) { _, selectedID in
            retainTab(selectedID)
        }
        .onChange(of: appState.tabs.map(\.id)) { _, tabIDs in
            mountedTabIDs.removeAll { !tabIDs.contains($0) }
        }
    }

    @ViewBuilder
    private func tabContent(for tab: WorkspaceTabKind, isActive: Bool) -> some View {
        switch tab {
        case .tableMetadata(_, let database):
            TableMetadataListView(database: database)
                .id(tab.id)
        case .tableData(let id, let database, let tableName):
            TableDataView(
                tabID: id,
                database: database,
                tableName: tableName,
                isMySQLMultiDB: appState.activeProfile?.kind == .mysql
            )
            .id(tab.id)
        case .tableStructure(let id, let database, let tableName):
            TableStructureView(tabID: id, database: database, tableName: tableName)
                .id(tab.id)
        case .sqlConsole(let id, let database, _):
            SQLConsoleView(consoleID: id, database: database, isActive: isActive)
                .id(tab.id)
        case .erDiagram(_, let database):
            ERDiagramView(database: database)
                .id(tab.id)
        case .notebook(_, let notebookID, _):
            SQLNotebookView(notebookID: notebookID)
                .id(tab.id)
        case .dashboard(_, let database):
            DashboardView(database: database, isActive: isActive)
                .id(tab.id)
        case .redisBrowser:
            RedisBrowserView()
                .id(tab.id)
        }
    }

    private func retainTab(_ tabID: UUID?) {
        guard let tabID, appState.tabs.contains(where: { $0.id == tabID }) else { return }
        mountedTabIDs.removeAll { $0 == tabID }
        mountedTabIDs.append(tabID)
    }

    private var welcomeView: some View {
        VStack(spacing: 20) {
            Spacer()
            Group {
                if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                   let icon = NSImage(contentsOf: iconURL) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 78, height: 78)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                } else {
                    Image(systemName: "cylinder.split.1x2.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.tint)
                }
            }

            VStack(spacing: 6) {
                Text("Querix")
                    .font(.largeTitle.weight(.bold))
                Text(appState.t("专为 macOS 打造的高速原生数据库工作台", "Fast, native database workspace for macOS"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(appState.t("支持直接拖入 .csv / .json / .sqlite / .duckdb / .parquet 文件快速打开", "Drop .csv / .json / .sqlite / .duckdb / .parquet files here to query instantly"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 12) {
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Label(appState.t("新建连接", "New Connection"), systemImage: "plus")
                        .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    Task { await appState.createAndConnectSampleDatabase() }
                } label: {
                    Label(appState.t("打开示例数据库", "Open Sample Database"), systemImage: "sparkles")
                        .frame(minWidth: 160)
                }
                .controlSize(.large)
            }

            if !appState.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(appState.t("已保存的连接", "Saved Connections"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            appState.showConnectionOrganizerSheet = true
                        } label: {
                            Label(appState.t("管理分组与标签", "Manage Groups & Tags"), systemImage: "folder.badge.gearshape")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(appState.profiles) { profile in
                                HStack(spacing: 8) {
                                    Button {
                                        Task { await appState.connect(to: profile) }
                                    } label: {
                                        HStack(spacing: 8) {
                                            EnvironmentBadge(environment: profile.environment)
                                            Text(profile.kind.displayName)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.14))
                                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                            Text(profile.name).fontWeight(.medium)
                                            if let grp = profile.groupName {
                                                Label(grp, systemImage: "folder")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            ForEach(profile.tags.prefix(3), id: \.self) { tag in
                                                ConnectionTagBadge(tag: tag)
                                            }
                                            Spacer()
                                            Text(profile.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Color(nsColor: .controlBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        appState.editingProfile = profile
                                        appState.showConnectionSheet = true
                                    } label: {
                                        Image(systemName: "slider.horizontal.3")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(appState.t("编辑连接", "Edit Connection"))
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 270)
                }
                .frame(maxWidth: 500)
                .padding(.top, 8)
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resolvedColorScheme: ColorScheme? {
        switch appState.themeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        continuation.resume(returning: url)
                        return
                    }
                    if let url = item as? URL {
                        continuation.resume(returning: url)
                        return
                    }
                    if let str = item as? String, let url = URL(string: str) {
                        continuation.resume(returning: url)
                        return
                    }
                    continuation.resume(returning: nil)
                }
            } else {
                continuation.resume(returning: nil)
            }
        }
    }
}
