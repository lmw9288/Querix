import SwiftUI
import AppKit
import TableForgeCore

struct SchemaSidebarView: View {
    @Environment(AppState.self) private var appState

    @State private var expandedDatabases: Set<String> = []
    @State private var showManageDBsPopover: Bool = false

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
                            appState.openTableMetadataList()
                        } label: {
                            Image(systemName: "list.bullet.below.rectangle")
                        }
                        .buttonStyle(.borderless)
                        .help("Open Table Metadata List")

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

                    if !profile.kind.isFileBased && !appState.availableDatabases.isEmpty {
                        Button {
                            showManageDBsPopover.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "cylinder.split.1x2")
                                    .font(.caption2)
                                Text(databaseSummaryText)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "checklist")
                                    .font(.caption2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showManageDBsPopover, arrowEdge: .bottom) {
                            manageDatabasesPopover
                        }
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
                    if appState.activeDatabases.isEmpty {
                        Text("Select one or more databases above to browse tables.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else if profile.kind.isFileBased || appState.activeDatabases.count == 1 {
                        let singleDB = appState.activeDatabases.first
                        databaseObjectGroups(database: singleDB)
                    } else {
                        ForEach(appState.activeDatabases, id: \.self) { dbName in
                            DisclosureGroup(
                                isExpanded: Binding(
                                    get: { expandedDatabases.contains(dbName) },
                                    set: { isOpen in
                                        if isOpen { expandedDatabases.insert(dbName) }
                                        else { expandedDatabases.remove(dbName) }
                                    }
                                )
                            ) {
                                databaseObjectGroups(database: dbName)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "cylinder.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                    Text(dbName)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    let count = appState.filteredObjects(for: dbName, kind: .table).count
                                    Text("\(count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .contextMenu {
                                    Button("Table Metadata List for \(dbName)") {
                                        appState.openTableMetadataList(database: dbName)
                                    }
                                    Button("New SQL Tab for \(dbName)") {
                                        appState.openNewSQLConsole(database: dbName)
                                    }
                                    Button("ER Diagram for \(dbName)") {
                                        appState.openERDiagram(database: dbName)
                                    }
                                    Divider()
                                    Button("Hide from Sidebar") {
                                        Task { await appState.toggleMountedDatabase(dbName) }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: appState.activeDatabases) { _, newDBs in
                    for db in newDBs {
                        expandedDatabases.insert(db)
                    }
                }
                .onAppear {
                    for db in appState.activeDatabases {
                        expandedDatabases.insert(db)
                    }
                }
            } else {
                savedConnectionsSidebar
            }
        }
        .frame(minWidth: 240)
    }

    private var databaseSummaryText: String {
        if appState.activeDatabases.isEmpty {
            return "Select Databases..."
        }
        if appState.activeDatabases.count == 1 {
            return appState.activeDatabases[0]
        }
        return "\(appState.activeDatabases.count) DBs mounted"
    }

    private var manageDatabasesPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mounted Databases")
                    .font(.headline)
                Spacer()
                Text("\(appState.activeDatabases.count) active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal], 12)

            Divider()

            List(appState.availableDatabases, id: \.self) { db in
                let isSelected = appState.activeDatabases.contains(db)
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(db)
                        .font(.system(.callout, design: .monospaced))
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    Task { await appState.toggleMountedDatabase(db) }
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 280, height: 320)
    }

    @ViewBuilder
    private func databaseObjectGroups(database: String?) -> some View {
        let tables = appState.filteredObjects(for: database, kind: .table)
        let views = appState.filteredObjects(for: database, kind: .view)
        let indexes = appState.filteredObjects(for: database, kind: .index)

        Section {
            ForEach(tables) { item in
                objectRow(item, database: database, icon: "tablecells", allowStructure: true)
            }
        } header: {
            HStack {
                Label("Tables (\(tables.count))", systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    appState.openTableMetadataList(database: database)
                } label: {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("View Table Metadata List")
            }
        }

        if !views.isEmpty {
            Section {
                ForEach(views) { item in
                    objectRow(item, database: database, icon: "eye", allowStructure: true)
                }
            } header: {
                Label("Views (\(views.count))", systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }

        if !indexes.isEmpty {
            Section {
                ForEach(indexes) { item in
                    objectRow(item, database: database, icon: "bolt.horizontal", allowStructure: false)
                }
            } header: {
                Label("Indexes (\(indexes.count))", systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func objectRow(_ item: DatabaseObjectSummary, database: String?, icon: String, allowStructure: Bool) -> some View {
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
                appState.openTableData(item.name, database: database)
            }
        }
        .contextMenu {
            if item.kind == .table || item.kind == .view {
                Button("Open Data") {
                    appState.openTableData(item.name, database: database)
                }
                Button("New SELECT Query") {
                    let conn = appState.connection(for: database)
                    let qualified: String
                    if let conn, let db = database, appState.activeProfile?.kind == .mysql {
                        qualified = conn.dialect.qualifiedTableName(table: item.name, schema: db)
                    } else {
                        qualified = conn?.dialect.quoteIdentifier(item.name) ?? "\"\(item.name)\""
                    }
                    appState.openNewSQLConsole(
                        database: database,
                        initialTitle: "SELECT \(item.name)",
                        initialSQL: "SELECT * FROM \(qualified) LIMIT 100;"
                    )
                }
            }
            if allowStructure {
                Button("View Structure & DDL") {
                    appState.openTableStructure(item.name, database: database)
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
