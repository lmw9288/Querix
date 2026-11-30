import SwiftUI
import TableForgeCore

struct WorkspaceView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView {
            SchemaSidebarView()
        } detail: {
            VStack(spacing: 0) {
                if let profile = appState.activeProfile, profile.environment == .production {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                        Text("PRODUCTION ENVIRONMENT — \(profile.name)")
                            .font(.caption.weight(.bold))
                        Spacer()
                        Text(profile.isReadOnly ? "Read-Only Locked" : "Read-Write Active")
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
                        Button("Dismiss") {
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
                    Label("New Connection", systemImage: "plus.circle")
                }
                .help("New Connection")

                Button {
                    appState.showLogViewerSheet = true
                } label: {
                    Label("Logs", systemImage: "doc.text.magnifyingglass")
                }
                .help("View Application Logs")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if let profile = appState.activeProfile {
                    Button {
                        Task { await appState.toggleReadOnlyForActiveConnection() }
                    } label: {
                        Label(
                            profile.isReadOnly ? "Read-Only" : "Read-Write",
                            systemImage: profile.isReadOnly ? "lock.fill" : "lock.open"
                        )
                    }
                    .tint(profile.isReadOnly ? .orange : .secondary)
                    .help("Toggle Read-Only Lock")

                    Button {
                        appState.showQuickOpenPalette = true
                    } label: {
                        Label("Quick Open", systemImage: "magnifyingglass")
                    }
                    .help("Quick Jump to Table or Command (⌘P)")

                    Button {
                        appState.openTableMetadataList()
                    } label: {
                        Label("Tables Metadata", systemImage: "list.bullet.below.rectangle")
                    }
                    .help("Open Database Table Metadata List")

                    Button {
                        appState.openERDiagram()
                    } label: {
                        Label("ER Diagram", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .help("Open Entity-Relationship Diagram")

                    Button {
                        appState.openNewSQLConsole()
                    } label: {
                        Label("New SQL Tab", systemImage: "terminal")
                    }
                    .keyboardShortcut("t", modifiers: .command)

                    Button {
                        appState.showAIAgentPanel.toggle()
                    } label: {
                        Label("AI Agent", systemImage: "sparkles")
                    }
                    .tint(appState.showAIAgentPanel ? .accentColor : .secondary)
                    .help("Toggle Autonomous AI Agent Panel (⌘I)")

                    Button {
                        appState.editingProfile = profile
                        appState.showConnectionSheet = true
                    } label: {
                        Label("Edit Connection", systemImage: "slider.horizontal.3")
                    }
                    .help("Edit Active Connection & Mounted Databases")

                    Button {
                        Task { await appState.disconnect() }
                    } label: {
                        Label("Disconnect", systemImage: "eject")
                    }
                }
            }
        }
        .sheet(isPresented: $state.showConnectionSheet) {
            ConnectionSheet(existingProfile: appState.editingProfile)
        }
        .sheet(isPresented: $state.showLogViewerSheet) {
            LogViewerSheet()
        }
        .sheet(isPresented: $state.showQuickOpenPalette) {
            QuickOpenPalette()
        }
        .alert(
            "Confirm Dangerous SQL",
            isPresented: Binding(
                get: { appState.dangerPrompt != nil },
                set: { if !$0 { appState.dangerPrompt = nil } }
            ),
            presenting: appState.dangerPrompt
        ) { prompt in
            Button("Cancel", role: .cancel) {
                appState.dangerPrompt = nil
            }
            Button("Execute Anyway", role: .destructive) {
                let action = prompt.onConfirm
                appState.dangerPrompt = nil
                action()
            }
        } message: { prompt in
            Text(prompt.warning)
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
                        Text(tab.displayTitle(showDatabasePrefix: appState.activeDatabases.count > 1))
                            .font(.callout.weight(isSelected ? .medium : .regular))
                            .lineLimit(1)
                        if dirtyCount > 0 {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                                .help("\(dirtyCount) pending change(s)")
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
                            Button("Duplicate SQL Tab") {
                                appState.duplicateSQLTab(tab.id)
                            }
                            Divider()
                        }
                        Button("Close Tab") {
                            appState.closeTab(tab.id)
                        }
                        Button("Close Other Tabs") {
                            appState.closeOtherTabs(keeping: tab.id)
                        }
                        .disabled(appState.tabs.count <= 1)
                        Button("Close Tabs to the Right") {
                            appState.closeTabsToRight(of: tab.id)
                        }
                        .disabled(appState.tabs.last?.id == tab.id)
                        Divider()
                        Button("Close All Tabs") {
                            appState.closeAllTabs()
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var workspaceStatusBar: some View {
        let tableCount = appState.objects.filter { $0.kind == .table }.count
        let viewCount = appState.objects.filter { $0.kind == .view }.count
        return HStack(spacing: 12) {
            if let profile = appState.activeProfile {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("\(profile.kind.displayName) · \(profile.name)")
                        .font(.caption.weight(.medium))
                }

                if !appState.activeDatabases.isEmpty {
                    Text("\(appState.activeDatabases.count) DB(s)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("\(tableCount) tables · \(viewCount) views")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let status = appState.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text("⌘P Quick Open · ⌘T New SQL · ⌘S Commit")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var activeTabContent: some View {
        if let selectedID = appState.selectedTabID,
           let tab = appState.tabs.first(where: { $0.id == selectedID }) {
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
            case .tableStructure(_, let database, let tableName):
                TableStructureView(database: database, tableName: tableName)
                    .id(tab.id)
            case .sqlConsole(let id, let database, _):
                SQLConsoleView(consoleID: id, database: database)
                    .id(tab.id)
            case .erDiagram(_, let database):
                ERDiagramView(database: database)
                    .id(tab.id)
            }
        } else {
            ContentUnavailableView {
                Label("Select a Table or Open a Query Console", systemImage: "cylinder.split.1x2")
            } actions: {
                Button("New SQL Console") {
                    appState.openNewSQLConsole()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var welcomeView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "cylinder.split.1x2.fill")
                .font(.system(size: 52))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("TableForge")
                    .font(.largeTitle.weight(.bold))
                Text("Fast, native database workspace for macOS")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Label("New Connection", systemImage: "plus")
                        .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    Task { await appState.createAndConnectSampleDatabase() }
                } label: {
                    Label("Open Sample Database", systemImage: "sparkles")
                        .frame(minWidth: 160)
                }
                .controlSize(.large)
            }

            if !appState.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Saved Connections")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(appState.profiles) { profile in
                        HStack(spacing: 8) {
                            Button {
                                Task { await appState.connect(to: profile) }
                            } label: {
                                HStack {
                                    EnvironmentBadge(environment: profile.environment)
                                    Text(profile.kind.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    Text(profile.name).fontWeight(.medium)
                                    Spacer()
                                    Text(profile.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(nsColor: .controlBackgroundColor))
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
                            .help("Edit Connection")
                        }
                    }
                }
                .frame(maxWidth: 460)
                .padding(.top, 8)
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
