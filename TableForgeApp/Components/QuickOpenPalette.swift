import SwiftUI
import TableForgeCore

struct QuickOpenPalette: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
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
    }

    private struct PaletteItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let target: ActionTarget
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Jump to table, view, or command...", text: $query)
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

            if items.isEmpty {
                ContentUnavailableView("No Matching Tables or Commands", systemImage: "magnifyingglass")
                    .frame(height: 240)
            } else {
                ScrollViewReader { proxy in
                    List(Array(items.enumerated()), id: \.element.id) { index, item in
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
                        if items.indices.contains(newIdx) {
                            proxy.scrollTo(items[newIdx].id, anchor: .center)
                        }
                    }
                }
                .frame(height: 300)
            }
        }
        .frame(width: 520)
        .onAppear {
            isSearchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            if !items.isEmpty {
                selectedIndex = min(items.count - 1, selectedIndex + 1)
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !items.isEmpty {
                selectedIndex = max(0, selectedIndex - 1)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private var items: [PaletteItem] {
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
                            subtitle: obj.kind == .table ? "Open Table Data" : "Open View Data",
                            icon: obj.kind == .table ? "tablecells" : "eye",
                            target: .openTableData(database: db, name: obj.name)
                        )
                    )
                }
                for obj in objs where obj.kind == .table {
                    list.append(
                        PaletteItem(
                            id: "struct.\(db ?? "default").\(obj.id)",
                            title: "\(prefix)\(obj.name) — Structure & DDL",
                            subtitle: "Inspect columns, indexes, foreign keys, ALTER TABLE",
                            icon: "list.bullet.rectangle",
                            target: .openTableStructure(database: db, name: obj.name)
                        )
                    )
                }
            }
            list.append(
                PaletteItem(
                    id: "cmd.table_metadata",
                    title: "Open Table Metadata List",
                    subtitle: "View rows, engine, size, columns, and comments for all tables",
                    icon: "list.bullet.below.rectangle",
                    target: .openTableMetadata(database: nil)
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.ai_agent",
                    title: appState.showAIAgentPanel ? "Hide AI Agent Panel" : "Open AI Agent Panel",
                    subtitle: "Autonomous SQL & Schema Agent (⌘I)",
                    icon: "sparkles",
                    target: .toggleAIAgent
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.new_sql",
                    title: "New SQL Query Tab",
                    subtitle: "Command (⌘T)",
                    icon: "terminal",
                    target: .newSQLConsole
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.er",
                    title: "Open ER Relationship Diagram",
                    subtitle: "Command",
                    icon: "point.3.connected.trianglepath.dotted",
                    target: .erDiagram
                )
            )
            list.append(
                PaletteItem(
                    id: "cmd.ro",
                    title: appState.isReadOnlyEffective ? "Unlock Read-Write Mode" : "Lock Read-Only Mode",
                    subtitle: "Command",
                    icon: appState.isReadOnlyEffective ? "lock.open" : "lock.fill",
                    target: .toggleReadOnly
                )
            )
        }

        list.append(
            PaletteItem(
                id: "cmd.logs",
                title: "View Application Logs",
                subtitle: "Command (⇧⌘L)",
                icon: "doc.text.magnifyingglass",
                target: .viewLogs
            )
        )

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return Array(list.prefix(40))
        }
        return Array(
            list.filter {
                $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
            }.prefix(40)
        )
    }

    private func executeSelected() {
        guard items.indices.contains(selectedIndex) else { return }
        execute(items[selectedIndex])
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
        }
    }
}
