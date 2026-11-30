import SwiftUI
import AppKit
import TableForgeCore

struct SchemaSidebarView: View {
    @Environment(AppState.self) private var appState

    @State private var tablesExpanded = true
    @State private var viewsExpanded = true
    @State private var indexesExpanded = false

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            if let profile = appState.activeProfile {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        EnvironmentBadge(environment: profile.environment)
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            Task { await appState.refreshSchema() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh Schema")
                    }

                    Text(profile.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !appState.availableDatabases.isEmpty && !profile.kind.isFileBased {
                        Menu {
                            ForEach(appState.availableDatabases, id: \.self) { dbName in
                                Button {
                                    Task { await appState.switchDatabase(to: dbName) }
                                } label: {
                                    HStack {
                                        Text(dbName)
                                        if dbName == profile.databaseName {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "cylinder")
                                    .font(.caption2)
                                Text(profile.databaseName ?? "Select Database")
                                    .font(.caption)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .menuStyle(.borderlessButton)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(profile.environment == .production ? Color.red.opacity(0.08) : Color.clear)

                Divider()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter objects...", text: $state.sidebarSearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !appState.sidebarSearchText.isEmpty {
                        Button {
                            appState.sidebarSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                Divider()

                List {
                    DisclosureGroup(isExpanded: $tablesExpanded) {
                        ForEach(appState.filteredTables) { item in
                            objectRow(item, icon: "tablecells", allowStructure: true)
                        }
                    } label: {
                        Label("Tables (\(appState.filteredTables.count))", systemImage: "folder")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup(isExpanded: $viewsExpanded) {
                        ForEach(appState.filteredViews) { item in
                            objectRow(item, icon: "eye", allowStructure: true)
                        }
                    } label: {
                        Label("Views (\(appState.filteredViews.count))", systemImage: "folder")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup(isExpanded: $indexesExpanded) {
                        ForEach(appState.filteredIndexes) { item in
                            objectRow(item, icon: "bolt.horizontal", allowStructure: false)
                        }
                    } label: {
                        Label("Indexes (\(appState.filteredIndexes.count))", systemImage: "folder")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.sidebar)
            } else {
                savedConnectionsSidebar
            }
        }
        .frame(minWidth: 230)
    }

    @ViewBuilder
    private func objectRow(_ item: DatabaseObjectSummary, icon: String, allowStructure: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .font(.caption)
            Text(item.name)
                .font(.callout)
                .lineLimit(1)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if item.kind == .table || item.kind == .view {
                appState.openTableData(item.name)
            }
        }
        .contextMenu {
            if item.kind == .table || item.kind == .view {
                Button("Open Data") {
                    appState.openTableData(item.name)
                }
                Button("New SELECT Query") {
                    let quoted = appState.activeConnection?.dialect.quoteIdentifier(item.name) ?? "\"\(item.name)\""
                    appState.openNewSQLConsole(
                        initialTitle: "SELECT \(item.name)",
                        initialSQL: "SELECT * FROM \(quoted) LIMIT 100;"
                    )
                }
            }
            if allowStructure {
                Button("View Structure & DDL") {
                    appState.openTableStructure(item.name)
                }
            }
            Divider()
            Button("Copy Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.name, forType: .string)
            }
        }
    }

    private var savedConnectionsSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connections")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            List {
                ForEach(appState.profiles) { profile in
                    HStack(spacing: 8) {
                        EnvironmentBadge(environment: profile.environment)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(profile.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        Task { await appState.connect(to: profile) }
                    }
                    .contextMenu {
                        Button("Connect") {
                            Task { await appState.connect(to: profile) }
                        }
                        Button("Edit...") {
                            appState.editingProfile = profile
                            appState.showConnectionSheet = true
                        }
                        Divider()
                        Button("Delete", role: .destructive) {
                            Task { await appState.deleteProfile(profile) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

struct EnvironmentBadge: View {
    let environment: ConnectionEnvironment

    var body: some View {
        Text(environment.shortTag)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.18))
            .foregroundStyle(badgeColor)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var badgeColor: Color {
        switch environment {
        case .development: return .blue
        case .staging: return .orange
        case .production: return .red
        }
    }
}
