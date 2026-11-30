import SwiftUI
import AppKit

final class TableForgeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

private struct ActiveAppStateFocusedKey: FocusedValueKey {
    typealias Value = AppState
}

extension FocusedValues {
    var activeAppState: AppState? {
        get { self[ActiveAppStateFocusedKey.self] }
        set { self[ActiveAppStateFocusedKey.self] = newValue }
    }
}

private struct WorkspaceWindowRoot: View {
    @State private var appState = AppState()

    var body: some View {
        WorkspaceView()
            .environment(appState)
            .focusedSceneValue(\.activeAppState, appState)
            .frame(minWidth: 960, minHeight: 620)
    }
}

struct TableForgeApp: App {
    @NSApplicationDelegateAdaptor(TableForgeAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.activeAppState) private var focusedAppState
    @State private var fallbackAppState = AppState()

    private var currentState: AppState {
        focusedAppState ?? fallbackAppState
    }

    var body: some Scene {
        WindowGroup("TableForge", id: "workspace") {
            WorkspaceWindowRoot()
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(currentState.t("新建工作区窗口", "New Workspace Window")) {
                    openWindow(id: "workspace")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button(currentState.t("新建连接...", "New Connection...")) {
                    currentState.openNewConnection()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button(currentState.t("管理连接分组与标签...", "Manage Connection Groups & Tags...")) {
                    currentState.showConnectionOrganizerSheet = true
                }

                Button(currentState.t("批量导入 / 导出连接...", "Import / Export Connections...")) {
                    currentState.showConnectionTransferSheet = true
                }

                Divider()

                Button(currentState.t("新建数据表...", "Create New Table...")) {
                    currentState.showCreateTableSheet = true
                }
                .disabled(currentState.activeConnection == nil || currentState.isReadOnlyEffective)

                Button(currentState.t("导入 CSV / JSON 数据...", "Import CSV / JSON Data...")) {
                    currentState.showDataImportSheet = true
                }
                .disabled(currentState.activeConnection == nil || currentState.isReadOnlyEffective)

                Button(currentState.t("数据库备份导出 (.sql) 与跨库迁移...", "Backup Dump & Cross-DB Migrate...")) {
                    currentState.showDatabaseDumpSheet = true
                }
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("库表结构对比 (Schema Diff)...", "Schema Diff...")) {
                    currentState.showSchemaDiffSheet = true
                }
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("服务器监控与维护...", "Server Monitor & Maintenance...")) {
                    currentState.showServerMonitorSheet = true
                }
                .disabled(currentState.activeConnection == nil)

                Divider()

                Button(currentState.t("敏感字段脱敏规则...", "Data Masking Rules...")) {
                    currentState.showDataMaskingSheet = true
                }

                Button(currentState.t("写操作审计流水...", "Write Audit Log...")) {
                    currentState.showAuditLogSheet = true
                }

                Button(currentState.t("行级 Undo 快照与变更工单...", "Row Undo Backups & Tickets...")) {
                    currentState.showRowUndoSheet = true
                }

                Button(currentState.t("Schema 健康体检 (Linter)...", "Schema Health Linter...")) {
                    currentState.showSchemaLinterSheet = true
                }
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("可视化查询生成器...", "Visual Query Builder...")) {
                    currentState.showVisualQueryBuilderSheet = true
                }
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("本地只读 MCP Server 配置...", "MCP Server Setup...")) {
                    currentState.showMCPSetupSheet = true
                }

                Button(currentState.t("外观与排版设置...", "Appearance & Typography...")) {
                    currentState.showAppearanceSheet = true
                }

                Divider()

                Button(currentState.t("新建 SQL 查询页", "New SQL Tab")) {
                    currentState.openNewSQLConsole()
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("快速跳转表或命令...", "Quick Open Table / Command...")) {
                    currentState.showQuickOpenPalette = true
                }
                .keyboardShortcut("p", modifiers: .command)

                Button(currentState.t("关闭当前页签", "Close Active Tab")) {
                    currentState.closeSelectedTab()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(currentState.tabs.isEmpty)

                Button(currentState.t("表元数据总览", "Tables Metadata Overview")) {
                    currentState.openTableMetadataList()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("切换 AI Agent 面板", "Toggle AI Agent Panel")) {
                    currentState.showAIAgentPanel.toggle()
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(currentState.activeConnection == nil)

                Button(currentState.t("刷新表结构", "Refresh Schema")) {
                    Task { await currentState.refreshSchema() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(currentState.activeConnection == nil)

                Divider()

                Button(currentState.t("查看应用日志...", "View Application Logs...")) {
                    currentState.showLogViewerSheet = true
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }

            CommandMenu(currentState.t("页签", "Tabs")) {
                Button(currentState.t("上一个页签", "Previous Tab")) {
                    currentState.selectAdjacentTab(offset: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(currentState.tabs.count < 2)

                Button(currentState.t("下一个页签", "Next Tab")) {
                    currentState.selectAdjacentTab(offset: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(currentState.tabs.count < 2)

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button(currentState.t("切换到第 \(index) 个页签", "Tab \(index)")) {
                        currentState.selectTab(at: index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                    .disabled(currentState.tabs.count < index)
                }
            }

            CommandMenu(currentState.t("语言 / Language", "Language / 语言")) {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        currentState.setLanguage(lang)
                    } label: {
                        HStack {
                            Text(lang.displayName)
                            if currentState.language == lang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        }
    }
}
