import SwiftUI

@main
struct TableForgeApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("TableForge") {
            WorkspaceView()
                .environment(appState)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(appState.t("新建连接...", "New Connection...")) {
                    appState.openNewConnection()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button(appState.t("管理连接分组与标签...", "Manage Connection Groups & Tags...")) {
                    appState.showConnectionOrganizerSheet = true
                }

                Button(appState.t("批量导入 / 导出连接...", "Import / Export Connections...")) {
                    appState.showConnectionTransferSheet = true
                }

                Divider()

                Button(appState.t("新建数据表...", "Create New Table...")) {
                    appState.showCreateTableSheet = true
                }
                .disabled(appState.activeConnection == nil || appState.isReadOnlyEffective)

                Button(appState.t("导入 CSV / JSON 数据...", "Import CSV / JSON Data...")) {
                    appState.showDataImportSheet = true
                }
                .disabled(appState.activeConnection == nil || appState.isReadOnlyEffective)

                Button(appState.t("库表结构对比 (Schema Diff)...", "Schema Diff...")) {
                    appState.showSchemaDiffSheet = true
                }
                .disabled(appState.activeConnection == nil)

                Button(appState.t("服务器监控与维护...", "Server Monitor & Maintenance...")) {
                    appState.showServerMonitorSheet = true
                }
                .disabled(appState.activeConnection == nil)

                Divider()

                Button(appState.t("外观与排版设置...", "Appearance & Typography...")) {
                    appState.showAppearanceSheet = true
                }

                Button(appState.t("新建 SQL 查询页", "New SQL Tab")) {
                    appState.openNewSQLConsole()
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appState.activeConnection == nil)

                Button(appState.t("快速跳转表或命令...", "Quick Open Table / Command...")) {
                    appState.showQuickOpenPalette = true
                }
                .keyboardShortcut("p", modifiers: .command)

                Button(appState.t("关闭当前页签", "Close Active Tab")) {
                    appState.closeSelectedTab()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(appState.tabs.isEmpty)

                Button(appState.t("表元数据总览", "Tables Metadata Overview")) {
                    appState.openTableMetadataList()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(appState.activeConnection == nil)

                Button(appState.t("切换 AI Agent 面板", "Toggle AI Agent Panel")) {
                    appState.showAIAgentPanel.toggle()
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(appState.activeConnection == nil)

                Button(appState.t("刷新表结构", "Refresh Schema")) {
                    Task { await appState.refreshSchema() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appState.activeConnection == nil)

                Divider()

                Button(appState.t("查看应用日志...", "View Application Logs...")) {
                    appState.showLogViewerSheet = true
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }

            CommandMenu(appState.t("页签", "Tabs")) {
                Button(appState.t("上一个页签", "Previous Tab")) {
                    appState.selectAdjacentTab(offset: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(appState.tabs.count < 2)

                Button(appState.t("下一个页签", "Next Tab")) {
                    appState.selectAdjacentTab(offset: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(appState.tabs.count < 2)

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button(appState.t("切换到第 \(index) 个页签", "Tab \(index)")) {
                        appState.selectTab(at: index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                    .disabled(appState.tabs.count < index)
                }
            }

            CommandMenu(appState.t("语言 / Language", "Language / 语言")) {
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
        }
    }
}
