import SwiftUI
import AppKit
import TableForgeCore

struct SchemaSidebarView: View {
    @Environment(AppState.self) private var appState

    @State private var searchText: String = ""
    @State private var debouncedSearchText: String = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var objectFilter: SidebarObjectKindFilter = .all
    @State private var showManageDBsPopover: Bool = false
    @State private var dbPopoverSearch: String = ""
    @State private var connectionSearchText: String = ""
    @State private var expandToggleToken: Int = 0
    @State private var shouldExpandAll: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            if let profile = appState.activeProfile {
                connectedHeader(profile: profile)
                Divider()
                searchAndFilterBar
                Divider()

                FastSchemaOutlineView(
                    appState: appState,
                    language: appState.language,
                    schemaRevision: appState.schemaRevision,
                    activeDatabases: appState.activeDatabases,
                    searchText: debouncedSearchText,
                    kindFilter: objectFilter,
                    activeTabKey: activeTabObjectKey,
                    expandToggleToken: expandToggleToken,
                    shouldExpandAllOnToggle: shouldExpandAll,
                    onOpenData: { db, tableName in
                        appState.openTableData(tableName, database: db)
                    },
                    onOpenStructure: { db, tableName in
                        appState.openTableStructure(tableName, database: db)
                    },
                    onOpenSelectQuery: { db, tableName in
                        openSelectQuery(tableName: tableName, database: db)
                    },
                    onOpenMetadataList: { db in
                        appState.openTableMetadataList(database: db)
                    },
                    onOpenERDiagram: { db in
                        appState.openERDiagram(database: db)
                    },
                    onOpenNewSQL: { db in
                        appState.openNewSQLConsole(database: db)
                    },
                    onHideDatabase: { db in
                        Task { await appState.toggleMountedDatabase(db) }
                    },
                    onCopyText: { text, status in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        appState.statusMessage = status
                    },
                    onLoadColumns: { db, tableName in
                        Task { _ = await appState.loadColumnsIfNeeded(database: db, table: tableName) }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                connectedBottomBar(profile: profile)
            } else {
                savedConnectionsSidebar
            }
        }
        .frame(minWidth: 230, idealWidth: 260)
        .onChange(of: searchText) { _, newValue in
            appState.sidebarSearchText = newValue
            searchDebounceTask?.cancel()
            if newValue.isEmpty {
                debouncedSearchText = ""
                return
            }
            searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
                debouncedSearchText = newValue
            }
        }
    }

    // MARK: - Top Header (Clean TablePlus-style Connection Switcher)

    private func connectedHeader(profile: ConnectionProfile) -> some View {
        HStack(spacing: 6) {
            Menu {
                Section(appState.t("切换连接", "Switch Connection")) {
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
                Button(appState.t("编辑当前连接...", "Edit Connection...")) {
                    appState.editingProfile = profile
                    appState.showConnectionSheet = true
                }
                Button(appState.t("新建连接...", "New Connection...")) {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                }
                Divider()
                Button(appState.t("断开连接", "Disconnect"), role: .destructive) {
                    Task { await appState.disconnect() }
                }
            } label: {
                HStack(spacing: 6) {
                    EnvironmentBadge(environment: profile.environment)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(profile.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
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
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(profile.environment == .production ? Color.red.opacity(0.08) : Color.clear)
    }

    // MARK: - Search & Kind Filter

    private var searchAndFilterBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(appState.t("筛选表名、字段...", "Filter tables, columns..."), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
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
                ForEach(SidebarObjectKindFilter.allCases) { kind in
                    Text(kind.title(for: appState.language)).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Clean Bottom Action Bar (TablePlus / Sequel Ace style)

    private func connectedBottomBar(profile: ConnectionProfile) -> some View {
        HStack(spacing: 10) {
            if !profile.kind.isFileBased && !appState.availableDatabases.isEmpty {
                Button {
                    showManageDBsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cylinder.split.1x2")
                        Text(appState.t("库 (\(appState.activeDatabases.count))", "DBs (\(appState.activeDatabases.count))"))
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(appState.t("挂载/隐藏数据库", "Mount / Unmount Databases"))
                .popover(isPresented: $showManageDBsPopover, arrowEdge: .top) {
                    manageDatabasesPopover
                }
            }

            Button {
                appState.openTableMetadataList()
            } label: {
                Image(systemName: "list.bullet.below.rectangle")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help(appState.t("表元数据列表", "Table Metadata Overview"))

            Button {
                appState.openNewSQLConsole()
            } label: {
                Image(systemName: "terminal")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help(appState.t("新建 SQL 页签", "New SQL Tab"))

            Spacer()

            if appState.activeDatabases.count > 1 {
                Button {
                    shouldExpandAll.toggle()
                    expandToggleToken &+= 1
                } label: {
                    Image(systemName: shouldExpandAll ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(shouldExpandAll ? appState.t("折叠全部库", "Collapse Databases") : appState.t("展开全部库", "Expand Databases"))
            }

            Button {
                Task { await appState.refreshSchema() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(appState.isLoadingSchema)
            .help(appState.t("刷新结构", "Refresh Schema"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Manage Databases Popover

    private var manageDatabasesPopover: some View {
        let q = dbPopoverSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? appState.availableDatabases : appState.availableDatabases.filter { $0.lowercased().contains(q) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(appState.t("已挂载数据库", "Mounted Databases"))
                    .font(.headline)
                Spacer()
                Text("\(appState.activeDatabases.count) / \(appState.availableDatabases.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding([.top, .horizontal], 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(appState.t("筛选数据库...", "Filter databases..."), text: $dbPopoverSearch)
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
                Text(appState.t("连接列表", "Connections"))
                    .font(.headline)
                Spacer()
                Button {
                    appState.editingProfile = nil
                    appState.showConnectionSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help(appState.t("新建连接", "New Connection"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if appState.profiles.count > 2 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(appState.t("筛选连接...", "Filter connections..."), text: $connectionSearchText)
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
                    Text(appState.profiles.isEmpty ? appState.t("暂无保存的连接", "No saved connections yet.") : appState.t("无匹配的连接", "No matching connections."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(appState.t("新建连接...", "New Connection...")) {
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
                            ConnectionProfileSidebarRow(
                                profile: profile,
                                language: appState.language,
                                onConnect: {
                                    Task { await appState.connect(to: profile) }
                                },
                                onEdit: {
                                    appState.editingProfile = profile
                                    appState.showConnectionSheet = true
                                },
                                onDuplicate: {
                                    Task { await appState.duplicateProfile(profile) }
                                },
                                onDelete: {
                                    Task { await appState.deleteProfile(profile) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Helpers

    private var activeTabObjectKey: String? {
        guard let selectedID = appState.selectedTabID,
              let tab = appState.tabs.first(where: { $0.id == selectedID }) else { return nil }
        switch tab {
        case .tableData(_, let db, let tableName), .tableStructure(_, let db, let tableName):
            let resolvedDB = db ?? appState.activeDatabases.first ?? (appState.activeProfile?.kind.isFileBased == true ? "main" : nil)
            guard let resolvedDB else { return nil }
            return "\(resolvedDB):\(tableName)"
        default:
            return nil
        }
    }

    private func openSelectQuery(tableName: String, database: String) {
        let conn = appState.connection(for: database)
        let qualified: String
        if let conn, appState.activeProfile?.kind == .mysql {
            qualified = conn.dialect.qualifiedTableName(table: tableName, schema: database)
        } else {
            qualified = conn?.dialect.quoteIdentifier(tableName) ?? "\"\(tableName)\""
        }
        appState.openNewSQLConsole(
            database: database,
            initialTitle: "SELECT \(tableName)",
            initialSQL: "SELECT * FROM \(qualified) LIMIT 100;"
        )
    }
}

private struct ConnectionProfileSidebarRow: View {
    let profile: ConnectionProfile
    let language: AppLanguage
    let onConnect: () -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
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
            Button(language.t("连接", "Connect")) {
                onConnect()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .opacity(isHovered ? 1.0 : 0.72)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isHovered ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) {
            onConnect()
        }
        .contextMenu {
            Button(language.t("连接", "Connect"), action: onConnect)
            Button(language.t("编辑...", "Edit..."), action: onEdit)
            Button(language.t("复制连接", "Duplicate"), action: onDuplicate)
            Divider()
            Button(language.t("删除", "Delete"), role: .destructive, action: onDelete)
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
