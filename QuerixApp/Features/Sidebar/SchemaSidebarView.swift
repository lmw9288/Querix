import SwiftUI
import AppKit
import QuerixCore

struct SchemaSidebarView: View {
    @Environment(AppState.self) private var appState

    @State private var searchText: String = ""
    @State private var debouncedSearchText: String = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var objectFilter: SidebarObjectKindFilter = .all
    @State private var showManageDBsPopover: Bool = false
    @State private var dbPopoverSearch: String = ""
    @State private var connectionSearchText: String = ""
    @State private var selectedTagFilter: String? = nil
    @State private var collapsedGroupKeys: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "querix.collapsed_connection_groups") ?? []
    )
    @State private var newGroupTargetProfileID: UUID? = nil
    @State private var newGroupInput: String = ""
    @State private var newTagTargetProfileID: UUID? = nil
    @State private var newTagInput: String = ""
    @State private var renamingGroupOldName: String? = nil
    @State private var renamingGroupInput: String = ""
    @State private var expandToggleToken: Int = 0
    @State private var shouldExpandAll: Bool = false
    @State private var showConnectionSwitcherPopover: Bool = false
    @State private var switcherSearchText: String = ""
    @State private var switcherEnvFilter: ConnectionEnvironment? = nil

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
                    connectionID: profile.id,
                    schemaRevision: appState.schemaRevision,
                    activeDatabases: appState.activeDatabases,
                    selectedSidebarDatabase: appState.selectedSidebarDatabase,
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
        .onChange(of: appState.activeProfile?.id) { _, _ in
            shouldExpandAll = appState.activeDatabases.count <= 1
        }
        .onChange(of: appState.activeDatabases) { _, dbs in
            if dbs.count <= 1 {
                shouldExpandAll = true
            }
        }
    }

    // MARK: - Top Header (Clean TablePlus-style Connection Switcher)

    private func connectedHeader(profile: ConnectionProfile) -> some View {
        HStack(spacing: 6) {
            Button {
                showConnectionSwitcherPopover.toggle()
            } label: {
                HStack(spacing: 7) {
                    EnvironmentBadge(environment: profile.environment, language: appState.language)
                        .fixedSize()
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
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showConnectionSwitcherPopover, arrowEdge: .bottom) {
                connectionSwitcherPopover(activeProfile: profile)
            }

            if appState.isLoadingSchema {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(profile.environment == .production ? Color.red.opacity(0.08) : Color.clear)
    }

    private func connectionSwitcherPopover(activeProfile: ConnectionProfile) -> some View {
        let q = switcherSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = appState.profiles.filter { item in
            if let env = switcherEnvFilter, item.environment != env { return false }
            guard !q.isEmpty else { return true }
            return item.name.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || (item.groupName?.lowercased().contains(q) ?? false)
                || item.environment.shortTag.lowercased().contains(q)
                || item.tags.contains { $0.lowercased().contains(q) }
        }
        let buckets = groupedProfilesForSwitcher(filtered)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(appState.t("搜索连接名、IP、库名或环境...", "Search connection, host, DB..."), text: $switcherSearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 6) {
                    envFilterPill(title: appState.t("全部", "All"), env: nil)
                    envFilterPill(title: appState.t("生产", "PROD"), env: .production)
                    envFilterPill(title: appState.t("预发", "STG"), env: .staging)
                    envFilterPill(title: appState.t("测试/开发", "DEV"), env: .development)
                    Spacer()
                }
            }
            .padding(10)

            Divider()

            if buckets.isEmpty {
                Spacer()
                Text(appState.t("无匹配连接", "No matching connections"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(buckets, id: \.key) { bucket in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bucket.title)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)

                                ForEach(bucket.items) { saved in
                                    let isActive = saved.id == activeProfile.id
                                    HStack(spacing: 8) {
                                        Button {
                                            showConnectionSwitcherPopover = false
                                            guard saved.id != activeProfile.id else { return }
                                            Task { await appState.connect(to: saved) }
                                        } label: {
                                            HStack(spacing: 8) {
                                                EnvironmentBadge(environment: saved.environment, language: appState.language)
                                                    .fixedSize()

                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 5) {
                                                        Text(saved.name)
                                                            .font(.callout.weight(isActive ? .semibold : .medium))
                                                            .lineLimit(1)
                                                        Text(saved.kind.displayName)
                                                            .font(.system(size: 9, weight: .semibold))
                                                            .padding(.horizontal, 4)
                                                            .padding(.vertical, 1)
                                                            .background(Color.secondary.opacity(0.14))
                                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                                        if saved.isReadOnly {
                                                            Image(systemName: "lock.fill")
                                                                .font(.system(size: 9))
                                                                .foregroundStyle(.orange)
                                                        }
                                                    }
                                                    Text(saved.subtitle)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                }

                                                Spacer()

                                                if isActive {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundStyle(.green)
                                                        .font(.caption)
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 6)
                                            .background(isActive ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor).opacity(0.5))
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            showConnectionSwitcherPopover = false
                                            appState.editingProfile = saved
                                            appState.showConnectionSheet = true
                                        } label: {
                                            Image(systemName: "slider.horizontal.3")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(appState.t("编辑此连接", "Edit Connection"))
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button(appState.t("新建连接", "New")) {
                    showConnectionSwitcherPopover = false
                    appState.openNewConnection()
                }
                .controlSize(.small)

                Button(appState.t("分组/标签", "Organize")) {
                    showConnectionSwitcherPopover = false
                    appState.showConnectionOrganizerSheet = true
                }
                .controlSize(.small)

                Spacer()

                Button(appState.t("断开", "Disconnect"), role: .destructive) {
                    showConnectionSwitcherPopover = false
                    Task { await appState.disconnect() }
                }
                .controlSize(.small)
            }
            .padding(10)
        }
        .frame(width: 360, height: 430)
    }

    private func envFilterPill(title: String, env: ConnectionEnvironment?) -> some View {
        let isSelected = switcherEnvFilter == env
        let tint: Color = {
            switch env {
            case .production: return .red
            case .staging: return .orange
            case .development: return .blue
            case nil: return .accentColor
            }
        }()
        return Button {
            switcherEnvFilter = env
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isSelected ? tint.opacity(0.20) : Color.secondary.opacity(0.10))
                .foregroundStyle(isSelected ? tint : .secondary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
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

            Menu {
                Button(appState.t("新建数据表...", "Create New Table...")) {
                    appState.showCreateTableSheet = true
                }
                .disabled(appState.isReadOnlyEffective)

                Button(appState.t("导入 CSV / JSON 数据...", "Import CSV / JSON...")) {
                    appState.showDataImportSheet = true
                }
                .disabled(appState.isReadOnlyEffective)

                Divider()

                Button(appState.t("结构巡检与索引建议...", "Schema Linter & Index Advisor...")) {
                    appState.showSchemaLinterSheet = true
                }

                Button(appState.t("库表结构对比 (Schema Diff)...", "Schema Diff...")) {
                    appState.showSchemaDiffSheet = true
                }

                Button(appState.t("表数据逐行对比 (Data Diff)...", "Table Data Diff...")) {
                    appState.showDataDiffSheet = true
                }

                Button(appState.t("SQL Runbook 笔记本...", "SQL Notebook Runbook...")) {
                    appState.openNewNotebook()
                }

                Button(appState.t("实时监控看板...", "Live Metrics Dashboard...")) {
                    appState.openDashboard()
                }

                if appState.activeProfile?.kind == .redis {
                    Button(appState.t("Redis 键值浏览器...", "Redis Key Browser...")) {
                        appState.openRedisBrowser()
                    }
                }

                Button(appState.t("服务器监控与维护...", "Server Monitor & Maintenance...")) {
                    appState.showServerMonitorSheet = true
                }

                Button(appState.t("备份导出与跨库迁移...", "Backup Dump & Migrate...")) {
                    appState.showDatabaseDumpSheet = true
                }

                Divider()

                Button(appState.t("外观与排版设置...", "Appearance & Typography...")) {
                    appState.showAppearanceSheet = true
                }
            } label: {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .help(appState.t("建表、导入、对比与运维工具", "Table, Import, Diff & Server Tools"))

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

    private struct ConnectionGroupBucket {
        let key: String
        let title: String
        let groupName: String?
        let items: [ConnectionProfile]
    }

    private func groupedProfilesForSwitcher(_ profiles: [ConnectionProfile]) -> [ConnectionGroupBucket] {
        buildGroupBuckets(from: profiles, includeEmptyRegisteredGroups: false)
    }

    private func buildGroupBuckets(from profiles: [ConnectionProfile], includeEmptyRegisteredGroups: Bool) -> [ConnectionGroupBucket] {
        var byGroupKey: [String: (title: String, items: [ConnectionProfile])] = [:]
        var ungrouped: [ConnectionProfile] = []

        if includeEmptyRegisteredGroups {
            for group in appState.allConnectionGroups {
                byGroupKey[group.lowercased()] = (group, [])
            }
        }

        for profile in profiles {
            if let grp = ConnectionProfile.normalizeGroupName(profile.groupName) {
                let key = grp.lowercased()
                var entry = byGroupKey[key] ?? (grp, [])
                entry.items.append(profile)
                byGroupKey[key] = entry
            } else {
                ungrouped.append(profile)
            }
        }

        var buckets: [ConnectionGroupBucket] = byGroupKey.values
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { entry in
                ConnectionGroupBucket(
                    key: "group:\(entry.title.lowercased())",
                    title: entry.title,
                    groupName: entry.title,
                    items: entry.items
                )
            }

        if !ungrouped.isEmpty || buckets.isEmpty {
            let ungroupedTitle = buckets.isEmpty
                ? appState.t("全部连接", "All Connections")
                : appState.t("未分组", "Ungrouped")
            buckets.append(
                ConnectionGroupBucket(
                    key: "__ungrouped__",
                    title: ungroupedTitle,
                    groupName: nil,
                    items: ungrouped
                )
            )
        }
        return buckets
    }

    private func isGroupCollapsed(_ key: String) -> Bool {
        collapsedGroupKeys.contains(key)
    }

    private func toggleGroupCollapsed(_ key: String) {
        if collapsedGroupKeys.contains(key) {
            collapsedGroupKeys.remove(key)
        } else {
            collapsedGroupKeys.insert(key)
        }
        UserDefaults.standard.set(Array(collapsedGroupKeys), forKey: "querix.collapsed_connection_groups")
    }

    private var savedConnectionsSidebar: some View {
        let q = connectionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredProfiles = appState.profiles.filter { profile in
            if let selectedTag = selectedTagFilter,
               !profile.tags.contains(where: { $0.caseInsensitiveCompare(selectedTag) == .orderedSame }) {
                return false
            }
            if q.isEmpty { return true }
            return profile.name.lowercased().contains(q)
                || profile.subtitle.lowercased().contains(q)
                || profile.kind.displayName.lowercased().contains(q)
                || (profile.groupName?.lowercased().contains(q) ?? false)
                || profile.tags.contains(where: { $0.lowercased().contains(q) })
        }

        let isFiltering = !q.isEmpty || selectedTagFilter != nil
        let buckets = buildGroupBuckets(
            from: filteredProfiles,
            includeEmptyRegisteredGroups: !isFiltering && !appState.allConnectionGroups.isEmpty
        )
        let shouldShowGroupHeaders = buckets.count > 1 || buckets.contains(where: { $0.groupName != nil })

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(appState.t("连接列表", "Connections"))
                    .font(.headline)
                Spacer()
                Button {
                    appState.showConnectionTransferSheet = true
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                }
                .buttonStyle(.borderless)
                .help(appState.t("批量导入 / 导出连接", "Import / Export Connections"))

                Button {
                    appState.showConnectionOrganizerSheet = true
                } label: {
                    Image(systemName: "folder.badge.gearshape")
                }
                .buttonStyle(.borderless)
                .help(appState.t("管理分组与标签", "Manage Groups & Tags"))

                Button {
                    appState.openNewConnection()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help(appState.t("新建连接", "New Connection"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if appState.profiles.count > 2 || !connectionSearchText.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(appState.t("搜索连接、分组或 #标签...", "Search name, group, or #tag..."), text: $connectionSearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !connectionSearchText.isEmpty {
                        Button {
                            connectionSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 10)
            }

            if !appState.allConnectionTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Button {
                            selectedTagFilter = nil
                        } label: {
                            Text(appState.t("全部", "All"))
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(selectedTagFilter == nil ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
                                .foregroundStyle(selectedTagFilter == nil ? Color.accentColor : .secondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(appState.allConnectionTags, id: \.self) { tag in
                            let isSelected = selectedTagFilter?.caseInsensitiveCompare(tag) == .orderedSame
                            let tint = ConnectionTagBadge.color(for: tag)
                            Button {
                                selectedTagFilter = isSelected ? nil : tag
                            } label: {
                                Text("#\(tag)")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(isSelected ? tint.opacity(0.24) : Color.secondary.opacity(0.1))
                                    .foregroundStyle(isSelected ? tint : .secondary)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(isSelected ? tint.opacity(0.45) : Color.clear, lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }

            if filteredProfiles.isEmpty && (buckets.isEmpty || isFiltering || appState.profiles.isEmpty) {
                VStack(spacing: 10) {
                    Spacer()
                    Text(appState.profiles.isEmpty
                         ? appState.t("暂无保存的连接", "No saved connections yet.")
                         : appState.t("无匹配的连接", "No matching connections."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if isFiltering {
                        Button(appState.t("清除筛选", "Clear Filters")) {
                            connectionSearchText = ""
                            selectedTagFilter = nil
                        }
                        .controlSize(.small)
                    } else {
                        Button(appState.t("新建连接...", "New Connection...")) {
                            appState.openNewConnection()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(buckets, id: \.key) { bucket in
                            if shouldShowGroupHeaders {
                                let collapsed = isGroupCollapsed(bucket.key)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 5) {
                                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 10)
                                        Image(systemName: bucket.groupName == nil ? "tray" : "folder.fill")
                                            .font(.caption2)
                                            .foregroundStyle(bucket.groupName == nil ? Color.secondary : Color.accentColor)
                                        Text(bucket.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("\(bucket.items.count)")
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            toggleGroupCollapsed(bucket.key)
                                        }
                                    }
                                    .contextMenu {
                                        Button(appState.t("在该分组新建连接...", "New Connection in Group...")) {
                                            appState.openNewConnection(inGroup: bucket.groupName)
                                        }
                                        if let groupName = bucket.groupName {
                                            Button(appState.t("重命名分组...", "Rename Group...")) {
                                                renamingGroupInput = groupName
                                                renamingGroupOldName = groupName
                                            }
                                            Button(appState.t("解散分组（保留连接）", "Ungroup (Keep Connections)"), role: .destructive) {
                                                Task { await appState.deleteGroup(groupName) }
                                            }
                                        }
                                        Divider()
                                        Button(appState.t("管理分组与标签...", "Manage Groups & Tags...")) {
                                            appState.showConnectionOrganizerSheet = true
                                        }
                                    }

                                    if !collapsed {
                                        if bucket.items.isEmpty {
                                            HStack {
                                                Text(appState.t("空分组", "Empty group"))
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                                Spacer()
                                                Button(appState.t("新建", "Add")) {
                                                    appState.openNewConnection(inGroup: bucket.groupName)
                                                }
                                                .buttonStyle(.borderless)
                                                .font(.caption2)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                        } else {
                                            ForEach(bucket.items) { profile in
                                                connectionSidebarRow(profile)
                                            }
                                        }
                                    }
                                }
                            } else {
                                ForEach(bucket.items) { profile in
                                    connectionSidebarRow(profile)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
        }
        .alert(
            appState.t("新建分组并移动连接", "New Group & Move Connection"),
            isPresented: Binding(
                get: { newGroupTargetProfileID != nil },
                set: { if !$0 { newGroupTargetProfileID = nil } }
            )
        ) {
            TextField(appState.t("分组名称", "Group name"), text: $newGroupInput)
            Button(appState.t("取消", "Cancel"), role: .cancel) { newGroupTargetProfileID = nil }
            Button(appState.t("确定", "Move")) {
                if let pid = newGroupTargetProfileID {
                    let groupName = newGroupInput
                    newGroupTargetProfileID = nil
                    Task { await appState.assignGroup(groupName, to: pid) }
                }
            }
        }
        .alert(
            appState.t("添加新标签", "Add New Tag"),
            isPresented: Binding(
                get: { newTagTargetProfileID != nil },
                set: { if !$0 { newTagTargetProfileID = nil } }
            )
        ) {
            TextField(appState.t("标签名", "Tag name"), text: $newTagInput)
            Button(appState.t("取消", "Cancel"), role: .cancel) { newTagTargetProfileID = nil }
            Button(appState.t("添加", "Add")) {
                if let pid = newTagTargetProfileID {
                    let tagName = newTagInput
                    newTagTargetProfileID = nil
                    Task { await appState.toggleTag(tagName, on: pid) }
                }
            }
        }
        .alert(
            appState.t("重命名分组", "Rename Group"),
            isPresented: Binding(
                get: { renamingGroupOldName != nil },
                set: { if !$0 { renamingGroupOldName = nil } }
            )
        ) {
            TextField(appState.t("新分组名称", "New group name"), text: $renamingGroupInput)
            Button(appState.t("取消", "Cancel"), role: .cancel) { renamingGroupOldName = nil }
            Button(appState.t("保存", "Save")) {
                if let old = renamingGroupOldName {
                    let next = renamingGroupInput
                    renamingGroupOldName = nil
                    Task { await appState.renameGroup(from: old, to: next) }
                }
            }
        }
    }

    @ViewBuilder
    private func connectionSidebarRow(_ profile: ConnectionProfile) -> some View {
        ConnectionProfileSidebarRow(
            profile: profile,
            language: appState.language,
            allGroups: appState.allConnectionGroups,
            allTags: appState.allConnectionTags,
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
            },
            onAssignGroup: { targetGroup in
                Task { await appState.assignGroup(targetGroup, to: profile.id) }
            },
            onNewGroupForProfile: {
                newGroupInput = ""
                newGroupTargetProfileID = profile.id
            },
            onToggleTag: { tag in
                Task { await appState.toggleTag(tag, on: profile.id) }
            },
            onNewTagForProfile: {
                newTagInput = ""
                newTagTargetProfileID = profile.id
            },
            onTapTag: { tag in
                selectedTagFilter = (selectedTagFilter?.caseInsensitiveCompare(tag) == .orderedSame) ? nil : tag
            }
        )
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
    let allGroups: [String]
    let allTags: [String]
    let onConnect: () -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    let onAssignGroup: (String?) -> Void
    let onNewGroupForProfile: () -> Void
    let onToggleTag: (String) -> Void
    let onNewTagForProfile: () -> Void
    let onTapTag: (String) -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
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

            if !profile.tags.isEmpty {
                TagFlowLayout(spacing: 4) {
                    ForEach(profile.tags, id: \.self) { tag in
                        Button {
                            onTapTag(tag)
                        } label: {
                            ConnectionTagBadge(tag: tag)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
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
            Divider()
            Menu(language.t("移动到分组", "Move to Group")) {
                ForEach(allGroups, id: \.self) { grp in
                    let isCurrent = profile.groupName?.caseInsensitiveCompare(grp) == .orderedSame
                    Button {
                        onAssignGroup(grp)
                    } label: {
                        HStack {
                            Text(grp)
                            if isCurrent {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if profile.groupName != nil {
                    Divider()
                    Button(language.t("移出分组（未分组）", "Remove from Group")) {
                        onAssignGroup(nil)
                    }
                }
                Divider()
                Button(language.t("新建分组...", "New Group..."), action: onNewGroupForProfile)
            }

            Menu(language.t("标签", "Tags")) {
                ForEach(allTags, id: \.self) { tag in
                    let hasTag = profile.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                    Button {
                        onToggleTag(tag)
                    } label: {
                        HStack {
                            Text("#\(tag)")
                            if hasTag {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !allTags.isEmpty {
                    Divider()
                }
                Button(language.t("添加新标签...", "Add New Tag..."), action: onNewTagForProfile)
            }
            Divider()
            Button(language.t("编辑...", "Edit..."), action: onEdit)
            Button(language.t("复制连接", "Duplicate"), action: onDuplicate)
            Divider()
            Button(language.t("删除", "Delete"), role: .destructive, action: onDelete)
        }
    }
}

struct EnvironmentBadge: View {
    let environment: ConnectionEnvironment
    var language: AppLanguage = .zhHans

    var body: some View {
        Text(badgeLabel)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.18))
            .foregroundStyle(badgeColor)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(badgeColor.opacity(0.35), lineWidth: 0.7)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var badgeLabel: String {
        switch environment {
        case .production: return language.t("生产", "PROD")
        case .staging: return language.t("预发", "STG")
        case .development: return language.t("测试", "DEV")
        }
    }

    private var badgeColor: Color {
        switch environment {
        case .development: return .blue
        case .staging: return .orange
        case .production: return .red
        }
    }
}
