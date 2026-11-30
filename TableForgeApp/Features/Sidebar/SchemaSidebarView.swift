import SwiftUI
import AppKit
import TableForgeCore

struct SchemaSidebarView: View {
    @Environment(AppState.self) private var appState

    private enum ObjectKindFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case table = "Tables"
        case view = "Views"
        case index = "Indexes"
        var id: String { rawValue }
    }

    @State private var expandedDatabases: Set<String> = []
    @State private var expandedTables: Set<String> = []
    @State private var loadingTables: Set<String> = []
    @State private var showUnmountedDatabases: Bool = false
    @State private var showManageDBsPopover: Bool = false
    @State private var dbPopoverSearch: String = ""
    @State private var objectFilter: ObjectKindFilter = .all
    @State private var connectionSearchText: String = ""
    @State private var hoveredRowID: String?
    @State private var hoveredDB: String?

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            if let profile = appState.activeProfile {
                connectedHeader(profile: profile)
                Divider()
                searchAndFilterBar(state: $state)
                Divider()
                connectedTreeScrollView(profile: profile)
            } else {
                savedConnectionsSidebar
            }
        }
        .frame(minWidth: 250)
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
    }

    // MARK: - Connected Header & Controls

    @ViewBuilder
    private func connectedHeader(profile: ConnectionProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    Section("Switch Connection") {
                        ForEach(appState.profiles) { saved in
                            Button {
                                guard saved.id != profile.id else { return }
                                Task { await appState.connect(to: saved) }
                            } label: {
                                HStack {
                                    Text(saved.name)
                                    if saved.id == profile.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Edit Connection...") {
                        appState.editingProfile = profile
                        appState.showConnectionSheet = true
                    }
                    Button("New Connection...") {
                        appState.editingProfile = nil
                        appState.showConnectionSheet = true
                    }
                    Divider()
                    Button("Disconnect", role: .destructive) {
                        Task { await appState.disconnect() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        EnvironmentBadge(environment: profile.environment)
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)

                Spacer()

                if appState.isLoadingSchema {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await appState.refreshSchema() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh Schema")
                }
            }

            Text(profile.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 6) {
                Button {
                    appState.openTableMetadataList()
                } label: {
                    Label("Metadata", systemImage: "list.bullet.below.rectangle")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open Database Table Metadata List")

                Button {
                    appState.openNewSQLConsole()
                } label: {
                    Label("SQL", systemImage: "terminal")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open New SQL Tab")

                if !profile.kind.isFileBased && !appState.availableDatabases.isEmpty {
                    Button {
                        showManageDBsPopover.toggle()
                    } label: {
                        Label("DBs (\(appState.activeDatabases.count))", systemImage: "cylinder.split.1x2")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Mount or Unmount Databases")
                    .popover(isPresented: $showManageDBsPopover, arrowEdge: .bottom) {
                        manageDatabasesPopover
                    }
                }

                Spacer()

                if appState.activeDatabases.count > 1 {
                    Button {
                        if expandedDatabases.count >= appState.activeDatabases.count {
                            expandedDatabases.removeAll()
                        } else {
                            expandedDatabases = Set(appState.activeDatabases)
                        }
                    } label: {
                        Image(systemName: expandedDatabases.count >= appState.activeDatabases.count ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help(expandedDatabases.count >= appState.activeDatabases.count ? "Collapse All Databases" : "Expand All Databases")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(profile.environment == .production ? Color.red.opacity(0.08) : Color.clear)
    }

    private func searchAndFilterBar(state: Bindable<AppState>) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter tables & columns...", text: state.sidebarSearchText)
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
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Picker("Kind", selection: $objectFilter) {
                ForEach(ObjectKindFilter.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Unified Tree Scroll View

    private func connectedTreeScrollView(profile: ConnectionProfile) -> some View {
        let dbs = appState.activeDatabases.isEmpty && profile.kind.isFileBased ? ["main"] : appState.activeDatabases
        let unmounted = unmountedServerDatabases

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if dbs.isEmpty {
                    VStack(spacing: 8) {
                        Text("No databases mounted.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if !unmounted.isEmpty {
                            Button("Select Databases...") {
                                showManageDBsPopover = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    ForEach(dbs, id: \.self) { dbName in
                        databaseSection(dbName: dbName, profile: profile)
                    }
                }

                if !profile.kind.isFileBased && !unmounted.isEmpty {
                    Divider()
                        .padding(.vertical, 6)

                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showUnmountedDatabases.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showUnmountedDatabases ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 12)
                            Image(systemName: "cylinder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Other Databases (\(unmounted.count))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showUnmountedDatabases {
                        ForEach(unmounted, id: \.self) { db in
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                Text(db)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Text("Mount")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                Task { await appState.toggleMountedDatabase(db) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func databaseSection(dbName: String, profile: ConnectionProfile) -> some View {
        let isExpanded = expandedDatabases.contains(dbName) || appState.activeDatabases.count <= 1
        let items = matchingObjects(for: dbName)
        let rowCountMap = rowCountEstimates(for: dbName)

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button {
                    if expandedDatabases.contains(dbName) {
                        expandedDatabases.remove(dbName)
                    } else {
                        expandedDatabases.insert(dbName)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)

                Image(systemName: "cylinder.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)

                Text(dbName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                Spacer()

                if hoveredDB == dbName {
                    Button {
                        appState.openTableMetadataList(database: dbName)
                    } label: {
                        Image(systemName: "list.bullet.below.rectangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Table Metadata List for \(dbName)")

                    Button {
                        appState.openNewSQLConsole(database: dbName)
                    } label: {
                        Image(systemName: "terminal")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("New SQL Tab for \(dbName)")
                } else {
                    Text("\(items.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(hoveredDB == dbName ? Color.secondary.opacity(0.08) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredDB = hovering ? dbName : (hoveredDB == dbName ? nil : hoveredDB)
            }
            .onTapGesture {
                if expandedDatabases.contains(dbName) {
                    expandedDatabases.remove(dbName)
                } else {
                    expandedDatabases.insert(dbName)
                }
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
                if !profile.kind.isFileBased && appState.activeDatabases.count > 1 {
                    Divider()
                    Button("Hide from Sidebar") {
                        Task { await appState.toggleMountedDatabase(dbName) }
                    }
                }
            }

            if isExpanded {
                if items.isEmpty {
                    Text("No matching objects")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 26)
                        .padding(.vertical, 4)
                } else {
                    ForEach(items) { item in
                        objectTreeRow(
                            item,
                            database: dbName,
                            estimatedRows: rowCountMap[item.name]
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func objectTreeRow(
        _ item: DatabaseObjectSummary,
        database: String,
        estimatedRows: Int64?
    ) -> some View {
        let key = "\(database).\(item.kind.rawValue).\(item.name)"
        let canExpandColumns = (item.kind == .table || item.kind == .view)
        let isExpanded = expandedTables.contains(key)
        let isActive = isActiveTabObject(database: database, name: item.name)
        let isHovered = hoveredRowID == key
        let matchedCols = matchingColumnNames(database: database, table: item.name)

        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if canExpandColumns {
                    Button {
                        toggleTableColumns(key: key, database: database, table: item.name)
                    } label: {
                        if loadingTables.contains(key) {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 12, height: 12)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Expand Columns")
                } else {
                    Spacer().frame(width: 12)
                }

                Image(systemName: iconName(for: item.kind))
                    .font(.caption)
                    .foregroundStyle(isActive ? Color.accentColor : iconTint(for: item.kind))

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.callout.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? Color.accentColor : .primary)
                        .lineLimit(1)
                    if !matchedCols.isEmpty {
                        Text("col: \(matchedCols.prefix(3).joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isHovered && canExpandColumns {
                    Button {
                        appState.openTableStructure(item.name, database: database)
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("View Structure & DDL")

                    Button {
                        openSelectQuery(item: item, database: database)
                    } label: {
                        Image(systemName: "play.rectangle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("New SELECT Query")
                } else if let estimatedRows, item.kind == .table {
                    Text(compactRowCount(estimatedRows))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isActive ? Color.accentColor.opacity(0.14) : (isHovered ? Color.secondary.opacity(0.08) : Color.clear))
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredRowID = hovering ? key : (hoveredRowID == key ? nil : hoveredRowID)
            }
            .onTapGesture {
                if canExpandColumns {
                    appState.openTableData(item.name, database: database)
                }
            }
            .contextMenu {
                if canExpandColumns {
                    Button("Open Data") {
                        appState.openTableData(item.name, database: database)
                    }
                    Button("New SELECT Query") {
                        openSelectQuery(item: item, database: database)
                    }
                    Button("View Structure & DDL") {
                        appState.openTableStructure(item.name, database: database)
                    }
                    Button(isExpanded ? "Collapse Columns" : "Show Columns") {
                        toggleTableColumns(key: key, database: database, table: item.name)
                    }
                    Divider()
                }
                Button("Copy Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.name, forType: .string)
                }
                Button("Copy Qualified Name") {
                    let conn = appState.connection(for: database)
                    let qualified = conn?.dialect.qualifiedTableName(table: item.name, schema: database) ?? "\(database).\(item.name)"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(qualified, forType: .string)
                }
            }

            if isExpanded, let cols = appState.cachedColumns(database: database, table: item.name) {
                ForEach(cols) { col in
                    let isColMatch = isColumnMatch(col.name)
                    HStack(spacing: 5) {
                        Image(systemName: col.isPrimaryKey ? "key.fill" : "circle.fill")
                            .font(.system(size: col.isPrimaryKey ? 9 : 4))
                            .foregroundStyle(col.isPrimaryKey ? Color.orange : Color.secondary.opacity(0.6))
                            .frame(width: 10)
                        Text(col.name)
                            .font(.system(.caption, design: .monospaced).weight(isColMatch ? .semibold : .regular))
                            .foregroundStyle(isColMatch ? Color.accentColor : .primary)
                            .lineLimit(1)
                        Spacer()
                        Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 36)
                    .padding(.trailing, 8)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(col.name, forType: .string)
                        appState.statusMessage = "Copied column '\(col.name)'"
                    }
                    .help("Click to copy column name '\(col.name)'")
                }
            }
        }
    }

    // MARK: - Manage Databases Popover

    private var manageDatabasesPopover: some View {
        let q = dbPopoverSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? appState.availableDatabases : appState.availableDatabases.filter { $0.lowercased().contains(q) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mounted Databases")
                    .font(.headline)
                Spacer()
                Text("\(appState.activeDatabases.count) active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal], 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter databases...", text: $dbPopoverSearch)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 12)

            Divider()

            List(list, id: \.self) { db in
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
        .frame(width: 290, height: 350)
    }

    // MARK: - Saved Connections Sidebar

    private var savedConnectionsSidebar: some View {
        let q = connectionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredProfiles = q.isEmpty ? appState.profiles : appState.profiles.filter {
            $0.name.lowercased().contains(q)
                || $0.subtitle.lowercased().contains(q)
                || $0.kind.displayName.lowercased().contains(q)
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connections")
                    .font(.headline)
                Spacer()
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("New Connection")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if appState.profiles.count > 2 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Filter connections...", text: $connectionSearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 10)
            }

            if filteredProfiles.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Text(appState.profiles.isEmpty ? "No saved connections yet." : "No matching connections.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("New Connection...") {
                        appState.editingProfile = nil
                        appState.showConnectionSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredProfiles) { profile in
                            let key = profile.id.uuidString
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
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("Connect") {
                                    Task { await appState.connect(to: profile) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .opacity(hoveredRowID == key ? 1.0 : 0.7)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(hoveredRowID == key ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .controlBackgroundColor).opacity(0.65))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                hoveredRowID = hovering ? key : (hoveredRowID == key ? nil : hoveredRowID)
                            }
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
                                Button("Duplicate") {
                                    Task { await appState.duplicateProfile(profile) }
                                }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    Task { await appState.deleteProfile(profile) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Helpers

    private var unmountedServerDatabases: [String] {
        let mounted = Set(appState.activeDatabases)
        return appState.availableDatabases.filter { !mounted.contains($0) }
    }

    private func matchingObjects(for database: String) -> [DatabaseObjectSummary] {
        let base = appState.objectsByDatabase[database] ?? (appState.activeDatabases.count <= 1 ? appState.objects : [])
        let kindFiltered = base.filter { obj in
            switch objectFilter {
            case .all: return true
            case .table: return obj.kind == .table
            case .view: return obj.kind == .view
            case .index: return obj.kind == .index
            }
        }
        let q = appState.sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return kindFiltered }
        return kindFiltered.filter { obj in
            if obj.name.lowercased().contains(q) { return true }
            if obj.kind == .table || obj.kind == .view,
               let cols = appState.cachedColumns(database: database, table: obj.name) {
                return cols.contains { $0.name.lowercased().contains(q) }
            }
            return false
        }
    }

    private func matchingColumnNames(database: String, table: String) -> [String] {
        let q = appState.sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty, !table.lowercased().contains(q),
              let cols = appState.cachedColumns(database: database, table: table) else {
            return []
        }
        return cols.map(\.name).filter { $0.lowercased().contains(q) }
    }

    private func isColumnMatch(_ columnName: String) -> Bool {
        let q = appState.sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !q.isEmpty && columnName.lowercased().contains(q)
    }

    private func rowCountEstimates(for database: String) -> [String: Int64] {
        var map: [String: Int64] = [:]
        for meta in appState.tableMetadataByDatabase[database] ?? [] {
            if let rows = meta.rowCountEstimate {
                map[meta.name] = rows
            }
        }
        return map
    }

    private func isActiveTabObject(database: String, name: String) -> Bool {
        guard let selectedID = appState.selectedTabID,
              let tab = appState.tabs.first(where: { $0.id == selectedID }) else { return false }
        switch tab {
        case .tableData(_, let db, let tableName), .tableStructure(_, let db, let tableName):
            return tableName == name && (db == nil || db == database)
        default:
            return false
        }
    }

    private func toggleTableColumns(key: String, database: String, table: String) {
        if expandedTables.contains(key) {
            expandedTables.remove(key)
            return
        }
        expandedTables.insert(key)
        if appState.cachedColumns(database: database, table: table) == nil {
            loadingTables.insert(key)
            Task {
                _ = await appState.loadColumnsIfNeeded(database: database, table: table)
                loadingTables.remove(key)
            }
        }
    }

    private func openSelectQuery(item: DatabaseObjectSummary, database: String) {
        let conn = appState.connection(for: database)
        let qualified: String
        if let conn, appState.activeProfile?.kind == .mysql {
            qualified = conn.dialect.qualifiedTableName(table: item.name, schema: database)
        } else {
            qualified = conn?.dialect.quoteIdentifier(item.name) ?? "\"\(item.name)\""
        }
        appState.openNewSQLConsole(
            database: database,
            initialTitle: "SELECT \(item.name)",
            initialSQL: "SELECT * FROM \(qualified) LIMIT 100;"
        )
    }

    private func iconName(for kind: TableObjectKind) -> String {
        switch kind {
        case .table: return "tablecells"
        case .view: return "eye"
        case .index: return "bolt.horizontal"
        }
    }

    private func iconTint(for kind: TableObjectKind) -> Color {
        switch kind {
        case .table: return .secondary
        case .view: return .orange
        case .index: return .purple
        }
    }

    private func compactRowCount(_ count: Int64) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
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
