import SwiftUI
import AppKit
import TableForgeCore

struct TableMetadataListView: View {
    @Environment(AppState.self) private var appState

    let database: String?

    @State private var selectedDBFilter: String = "__all__"
    @State private var kindFilter: KindFilter = .all
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isRefreshing: Bool = false
    @State private var selectedRowID: String?
    @State private var sortOrder: [KeyPathComparator<MetadataRow>] = [
        KeyPathComparator(\.sortDatabase),
        KeyPathComparator(\.sortName)
    ]

    private enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case tables = "Tables"
        case views = "Views"
        var id: String { rawValue }

        func title(for language: AppLanguage) -> String {
            switch self {
            case .all: return language.t("全部", "All")
            case .tables: return language.t("数据表", "Tables")
            case .views: return language.t("视图", "Views")
            }
        }
    }

    struct MetadataRow: Identifiable {
        let item: TableMetadataSummary

        var id: String { item.id }
        var sortDatabase: String { item.database ?? item.schema ?? "main" }
        var sortName: String { item.name.lowercased() }
        var sortKind: String { item.kind.rawValue }
        var sortEngine: String { (item.engine ?? "").lowercased() }
        var sortColumns: Int { item.columnCount ?? -1 }
        var sortRows: Int64 { item.rowCountEstimate ?? -1 }
        var sortDataBytes: Int64 { item.dataBytes ?? -1 }
        var sortIndexBytes: Int64 { item.indexBytes ?? -1 }
        var sortTotalBytes: Int64 { item.totalBytes ?? -1 }
        var sortComment: String { (item.comment ?? "").lowercased() }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            summaryStrip
            Divider()

            if filteredRows.isEmpty {
                ContentUnavailableView {
                    Label(
                        searchText.isEmpty ? appState.t("未找到数据表", "No Tables Found") : appState.t("没有匹配的数据表", "No Matching Tables"),
                        systemImage: "list.bullet.below.rectangle"
                    )
                } description: {
                    Text(searchText.isEmpty
                         ? appState.t("请刷新元数据或在侧边栏挂载数据库。", "Refresh metadata or mount a database from the sidebar.")
                         : appState.t("尝试清空搜索关键词或切换类型筛选。", "Try clearing your search or kind filter."))
                } actions: {
                    if !searchText.isEmpty {
                        Button(appState.t("清除筛选", "Clear Filter")) { searchText = "" }
                    } else {
                        Button(appState.t("刷新元数据", "Refresh Metadata")) { refresh() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(sortedRows, selection: $selectedRowID, sortOrder: $sortOrder) {
                    TableColumn(appState.t("数据库", "Database"), value: \.sortDatabase) { row in
                        Text(row.item.database ?? row.item.schema ?? "main")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 80, ideal: 115)

                    TableColumn(appState.t("表名", "Table Name"), value: \.sortName) { row in
                        HStack(spacing: 6) {
                            Image(systemName: row.item.kind == .view ? "eye" : "tablecells")
                                .font(.caption)
                                .foregroundStyle(row.item.kind == .view ? .orange : Color.accentColor)
                            Text(row.item.name)
                                .font(.system(.callout, design: .monospaced).weight(.medium))
                                .lineLimit(1)
                        }
                    }
                    .width(min: 150, ideal: 220)

                    TableColumn(appState.t("类型", "Type"), value: \.sortKind) { row in
                        Text(row.item.kind == .view ? "VIEW" : "TABLE")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((row.item.kind == .view ? Color.orange : Color.blue).opacity(0.14))
                            .foregroundStyle(row.item.kind == .view ? .orange : .blue)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .width(min: 62, ideal: 72)

                    TableColumn(appState.t("引擎", "Engine"), value: \.sortEngine) { row in
                        Text(row.item.engine ?? "—")
                            .font(.callout)
                            .foregroundStyle(row.item.engine == nil ? .tertiary : .primary)
                    }
                    .width(min: 70, ideal: 90)

                    TableColumn(appState.t("列数", "Cols"), value: \.sortColumns) { row in
                        Text(row.item.columnCount.map(String.init) ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 50, ideal: 60)

                    TableColumn(appState.t("估算行数", "Rows (Est.)"), value: \.sortRows) { row in
                        Text(row.item.rowCountEstimate.map(formatInteger) ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 85, ideal: 105)

                    TableColumn(appState.t("数据大小", "Data Size"), value: \.sortDataBytes) { row in
                        Text(row.item.dataBytes.map(formatBytes) ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 80, ideal: 95)

                    TableColumn(appState.t("索引大小", "Index Size"), value: \.sortIndexBytes) { row in
                        Text(row.item.indexBytes.map(formatBytes) ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 80, ideal: 95)

                    TableColumn(appState.t("总大小", "Total Size"), value: \.sortTotalBytes) { row in
                        Text(row.item.totalBytes.map(formatBytes) ?? "—")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 80, ideal: 100)

                    TableColumn(appState.t("注释", "Comment"), value: \.sortComment) { row in
                        Text(row.item.comment ?? "")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .width(min: 110, ideal: 200)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let firstID = ids.first,
                       let row = sortedRows.first(where: { $0.id == firstID }) {
                        rowContextMenu(row.item)
                    }
                } primaryAction: { ids in
                    if let firstID = ids.first,
                       let row = sortedRows.first(where: { $0.id == firstID }) {
                        appState.openTableData(row.item.name, database: row.item.database)
                    }
                }
            }

            if let selectedItem {
                Divider()
                inspectorStrip(selectedItem)
            }
        }
        .onAppear {
            if let database {
                selectedDBFilter = database
            } else {
                selectedDBFilter = "__all__"
            }
            if rawMetadata.isEmpty {
                refresh()
            }
        }
        .background {
            Button("") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Label(
                database.map { appState.t("\($0) — 数据表概览", "\($0) — Table Metadata") } ?? appState.t("数据表元数据概览", "Table Metadata Overview"),
                systemImage: "list.bullet.below.rectangle"
            )
            .font(.headline)

            if database == nil && appState.activeDatabases.count > 1 {
                Picker(appState.t("数据库", "Database"), selection: $selectedDBFilter) {
                    Text(appState.t("全部已挂载库 (\(appState.activeDatabases.count))", "All Mounted DBs (\(appState.activeDatabases.count))")).tag("__all__")
                    ForEach(appState.activeDatabases, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            Picker(appState.t("类型", "Kind"), selection: $kindFilter) {
                ForEach(KindFilter.allCases) { kind in
                    Text(kind.title(for: appState.language)).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(appState.t("搜索表名、引擎、注释 (⌘F)...", "Search tables, engine, comment (⌘F)..."), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($isSearchFocused)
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
            .frame(maxWidth: 260)

            Spacer()

            Button {
                copyCSVToClipboard()
            } label: {
                Label(appState.t("复制 CSV", "Copy CSV"), systemImage: "doc.on.doc")
            }
            .disabled(sortedRows.isEmpty)
            .help(appState.t("复制表元数据列表为 CSV", "Copy table metadata list as CSV"))

            Button {
                refresh()
            } label: {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(appState.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
            }
            .disabled(isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .help(appState.t("刷新表元数据 (⌘R)", "Refresh Table Metadata (⌘R)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var summaryStrip: some View {
        let items = filteredRows.map(\.item)
        let tableCount = items.filter { $0.kind == .table }.count
        let viewCount = items.filter { $0.kind == .view }.count
        let totalRows = items.compactMap(\.rowCountEstimate).reduce(0, +)
        let totalDataBytes = items.compactMap(\.dataBytes).reduce(0, +)
        let totalIndexBytes = items.compactMap(\.indexBytes).reduce(0, +)
        let totalBytes = items.compactMap(\.totalBytes).reduce(0, +)

        return HStack(spacing: 16) {
            statBadge(appState.t("数据表", "Tables"), value: "\(tableCount)", icon: "tablecells", tint: .blue)
            statBadge(appState.t("视图", "Views"), value: "\(viewCount)", icon: "eye", tint: .orange)
            statBadge(appState.t("估算总行数", "Est. Rows"), value: formatInteger(totalRows), icon: "number", tint: .secondary)
            if totalDataBytes > 0 {
                statBadge(appState.t("数据大小", "Data Size"), value: formatBytes(totalDataBytes), icon: "doc", tint: .secondary)
            }
            if totalIndexBytes > 0 {
                statBadge(appState.t("索引大小", "Index Size"), value: formatBytes(totalIndexBytes), icon: "bolt.horizontal", tint: .secondary)
            }
            if totalBytes > 0 {
                statBadge(appState.t("总占用", "Total Size"), value: formatBytes(totalBytes), icon: "internaldrive", tint: .secondary)
            }
            Spacer()
            Text(appState.t("双击任意行可浏览数据", "Double-click any row to browse data"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private func statBadge(_ label: String, value: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
            Text(label + ":")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
        }
    }

    @ViewBuilder
    private func inspectorStrip(_ item: TableMetadataSummary) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                    if let engine = item.engine {
                        Text(engine)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    if let collation = item.collation {
                        Text(collation)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 14) {
                    if let data = item.dataBytes {
                        Text(appState.t("数据: \(formatBytes(data))", "Data: \(formatBytes(data))"))
                    }
                    if let idx = item.indexBytes {
                        Text(appState.t("索引: \(formatBytes(idx))", "Index: \(formatBytes(idx))"))
                    }
                    if let autoInc = item.autoIncrement {
                        Text(appState.t("自增: \(formatInteger(autoInc))", "Auto-Inc: \(formatInteger(autoInc))"))
                    }
                    if let created = item.createdAt {
                        Text(appState.t("创建: \(created)", "Created: \(created)"))
                    }
                    if let updated = item.updatedAt {
                        Text(appState.t("更新: \(updated)", "Updated: \(updated)"))
                    }
                    if let comment = item.comment {
                        Text(appState.t("注释: \(comment)", "Comment: \(comment)"))
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Button(appState.t("打开数据", "Open Data")) {
                    appState.openTableData(item.name, database: item.database)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(appState.t("结构与 DDL", "Structure & DDL")) {
                    appState.openTableStructure(item.name, database: item.database)
                }
                .controlSize(.small)

                Button(appState.t("SELECT 查询", "SELECT Query")) {
                    openSelectQuery(for: item)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func rowContextMenu(_ item: TableMetadataSummary) -> some View {
        Button(appState.t("打开数据", "Open Data")) {
            appState.openTableData(item.name, database: item.database)
        }
        Button(appState.t("查看结构与 DDL", "View Structure & DDL")) {
            appState.openTableStructure(item.name, database: item.database)
        }
        Button(appState.t("新建 SELECT 查询", "New SELECT Query")) {
            openSelectQuery(for: item)
        }
        Divider()
        Button(appState.t("复制表名", "Copy Table Name")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.name, forType: .string)
        }
    }

    private func openSelectQuery(for item: TableMetadataSummary) {
        let targetDB = item.database ?? database
        let conn = appState.connection(for: targetDB)
        let qualified: String
        if let conn, let db = targetDB, appState.activeProfile?.kind == .mysql {
            qualified = conn.dialect.qualifiedTableName(table: item.name, schema: db)
        } else {
            qualified = conn?.dialect.quoteIdentifier(item.name) ?? "\"\(item.name)\""
        }
        appState.openNewSQLConsole(
            database: targetDB,
            initialTitle: "SELECT \(item.name)",
            initialSQL: "SELECT * FROM \(qualified) LIMIT 100;"
        )
    }

    private var activeScopeDatabase: String? {
        if let database { return database }
        return selectedDBFilter == "__all__" ? nil : selectedDBFilter
    }

    private var rawMetadata: [TableMetadataSummary] {
        appState.tableMetadata(for: activeScopeDatabase)
    }

    private var filteredRows: [MetadataRow] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rawMetadata
            .filter { item in
                switch kindFilter {
                case .all: break
                case .tables: if item.kind != .table { return false }
                case .views: if item.kind != .view { return false }
                }
                if q.isEmpty { return true }
                return item.name.lowercased().contains(q)
                    || (item.engine?.lowercased().contains(q) ?? false)
                    || (item.comment?.lowercased().contains(q) ?? false)
                    || (item.database?.lowercased().contains(q) ?? false)
            }
            .map(MetadataRow.init)
    }

    private var sortedRows: [MetadataRow] {
        filteredRows.sorted(using: sortOrder)
    }

    private var selectedItem: TableMetadataSummary? {
        guard let selectedRowID else { return nil }
        return sortedRows.first(where: { $0.id == selectedRowID })?.item
    }

    private func refresh() {
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            await appState.refreshTableMetadata(for: database ?? activeScopeDatabase)
        }
    }

    private func formatInteger(_ value: Int64) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func copyCSVToClipboard() {
        var lines = ["database,name,kind,engine,columns,row_estimate,data_bytes,index_bytes,total_bytes,auto_increment,collation,created_at,updated_at,comment"]
        for row in sortedRows {
            let i = row.item
            let fields: [String] = [
                i.database ?? i.schema ?? "",
                i.name,
                i.kind.rawValue,
                i.engine ?? "",
                i.columnCount.map(String.init) ?? "",
                i.rowCountEstimate.map(String.init) ?? "",
                i.dataBytes.map(String.init) ?? "",
                i.indexBytes.map(String.init) ?? "",
                i.totalBytes.map(String.init) ?? "",
                i.autoIncrement.map(String.init) ?? "",
                i.collation ?? "",
                i.createdAt ?? "",
                i.updatedAt ?? "",
                i.comment ?? ""
            ]
            let escaped = fields.map { field -> String in
                if field.contains(",") || field.contains("\"") || field.contains("\n") {
                    return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
                }
                return field
            }
            lines.append(escaped.joined(separator: ","))
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        appState.statusMessage = appState.t("已复制 \(sortedRows.count) 条表元数据为 CSV", "Copied \(sortedRows.count) table metadata rows as CSV")
    }
}
