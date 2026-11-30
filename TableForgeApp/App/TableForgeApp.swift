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
                Button("New Connection...") {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New SQL Tab") {
                    appState.openNewSQLConsole()
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appState.activeConnection == nil)

                Button("Quick Open Table / Command...") {
                    appState.showQuickOpenPalette = true
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Close Active Tab") {
                    appState.closeSelectedTab()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(appState.tabs.isEmpty)

                Button("Tables Metadata Overview") {
                    appState.openTableMetadataList()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(appState.activeConnection == nil)

                Button("Toggle AI Agent Panel") {
                    appState.showAIAgentPanel.toggle()
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(appState.activeConnection == nil)

                Button("Refresh Schema") {
                    Task { await appState.refreshSchema() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appState.activeConnection == nil)

                Divider()

                Button("View Application Logs...") {
                    appState.showLogViewerSheet = true
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }

            CommandMenu("Tabs") {
                Button("Previous Tab") {
                    appState.selectAdjacentTab(offset: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(appState.tabs.count < 2)

                Button("Next Tab") {
                    appState.selectAdjacentTab(offset: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(appState.tabs.count < 2)

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button("Tab \(index)") {
                        appState.selectTab(at: index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                    .disabled(appState.tabs.count < index)
                }
            }
        }
    }
}
