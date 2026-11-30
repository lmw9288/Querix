import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TableForgeCore

struct TableDataView: View {
    @Environment(AppState.self) private var appState
    let tabID: UUID
    let database: String?
    let tableName: String

    @State private var result: QueryResult?
    @State private var columns: [ColumnMetadata] = []
    @State private var pendingChanges: PendingChangeSet
    @State private var sortOrder: TableSortOrder?
    @State private var pageIndex: Int = 0
    @State private var pageSize: Int = 200
    @State private var exactTotalCount: Int64?
    @State private var isCountingExact: Bool = false
    @State private var hasRestoredTabState: Bool = false

    @State private var filterColumn: String = ""
    @State private var filterOperator: FilterOperator = .contains
    @State private var filterValue: String = ""
    @State private var activeFilter: TableFilter?
    @FocusState private var isFilterFocused: Bool

    @State private var isLoading: Bool = false
    @State private var localError: String?
    @State private var showSQLPreviewSheet: Bool = false
    @State private var previewSQLText: String = ""
    @State private var showAddRowSheet: Bool = false
    @State private var selectedRowIndex: Int?
    @State private var selectedCellColumn: String?
    @State private var showCellTransformBar: Bool = true
    @State private var showRowInspector: Bool = false

    init(tabID: UUID = UUID(), database: String?, tableName: String, isMySQLMultiDB: Bool = false) {
        self.tabID = tabID
        self.database = database
        self.tableName = tableName
        _pendingChanges = State(
            initialValue: PendingChangeSet(
                table: tableName,
                schema: isMySQLMultiDB ? database : nil
            )
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            filterAndActionBar
            Divider()

            if let localError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(localError).font(.callout)
                    Spacer()
                    Button(appState.t("关闭", "Dismiss")) { self.localError = nil }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if let result {
                let gridEditable = result.isEditable && !appState.isReadOnlyEffective
                HSplitView {
                    FastDataGridView(
                        result: result,
                        pendingChanges: pendingChanges,
                        sortOrder: sortOrder,
                        isEditable: gridEditable,
                        onSortColumn: { column in
                            toggleSort(column)
                        },
                        onEditCell: { rowIndex, columnName, newValue in
                            stageCellEdit(rowIndex: rowIndex, columnName: columnName, newValue: newValue)
                        },
                        onToggleDeleteRow: { rowIndex in
                            stageToggleDelete(rowIndex: rowIndex)
                        },
                        onSelectRow: { rowIdx in
                            selectedRowIndex = rowIdx
                        },
                        onSelectCell: { rowIdx, columnName in
                            selectedRowIndex = rowIdx
                            selectedCellColumn = columnName
                            showCellTransformBar = true
                        },
                        onDuplicateRow: { rowIdx in
                            duplicateRow(rowIdx)
                        },
                        onFilterByValue: { columnName, value in
                            filterByCellValue(column: columnName, value: value)
                        },
                        dialect: appState.connection(for: database)?.dialect,
                        language: appState.language
                    )

                    if showRowInspector, let selectedRowIndex {
                        RowInspectorView(
                            result: result,
                            rowIndex: selectedRowIndex,
                            pendingChanges: pendingChanges,
                            isEditable: gridEditable,
                            onUpdateCell: { colName, newVal in
                                stageCellEdit(rowIndex: selectedRowIndex, columnName: colName, newValue: newVal)
                            },
                            onClose: {
                                showRowInspector = false
                            }
                        )
                    }
                }
            } else if isLoading {
                Spacer()
                ProgressView(appState.t("正在加载 \(tableName)...", "Loading \(tableName)..."))
                Spacer()
            } else {
                Spacer()
                Text(appState.t("暂无数据。", "No data loaded."))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if let result,
               showCellTransformBar,
               let rowIdx = selectedRowIndex,
               let colName = selectedCellColumn,
               rowIdx >= 0,
               rowIdx < result.rows.count,
               let colIdx = result.columns.firstIndex(where: { $0.name == colName }),
               colIdx < result.rows[rowIdx].count {
                let colMeta = result.columns[colIdx]
                let cellValue = pendingChanges.effectiveValue(
                    rowIndex: rowIdx,
                    column: colName,
                    original: result.rows[rowIdx][colIdx]
                )
                let gridEditable = result.isEditable && !appState.isReadOnlyEffective && !pendingChanges.isRowMarkedForDelete(rowIdx)
                Divider()
                CellTransformBar(
                    rowIndex: rowIdx,
                    column: colMeta,
                    value: cellValue,
                    isEditable: gridEditable,
                    onApplyValue: { newValue in
                        stageCellEdit(rowIndex: rowIdx, columnName: colName, newValue: newValue)
                    },
                    onClose: {
                        showCellTransformBar = false
                    }
                )
            }

            if !pendingChanges.isEmpty {
                Divider()
                pendingChangesBar
            }

            Divider()
            paginationBar
        }
        .task(id: tabID) {
            if !hasRestoredTabState {
                hasRestoredTabState = true
                if let saved = appState.tableDataStates[tabID] {
                    pageIndex = saved.pageIndex
                    pageSize = saved.pageSize
                    sortOrder = saved.sortOrder
                    filterColumn = saved.filterColumn
                    filterOperator = saved.filterOperator
                    filterValue = saved.filterValue
                    activeFilter = saved.activeFilter
                }
            }
            await loadData()
        }
        .onChange(of: pendingChanges.totalChangeCount) { _, newCount in
            appState.pendingChangeCountsByTab[tabID] = newCount
        }
        .background {
            Button("") { isFilterFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
        .sheet(isPresented: $showSQLPreviewSheet) {
            SQLPreviewSheet(sql: previewSQLText) {
                await commitPendingChanges()
            }
        }
        .sheet(isPresented: $showAddRowSheet) {
            if !columns.isEmpty {
                AddRowSheet(tableName: tableName, columns: columns) { values in
                    _ = pendingChanges.addInsert(defaults: values)
                }
            }
        }
    }

    private var filterAndActionBar: some View {
        HStack(spacing: 8) {
            if !columns.isEmpty {
                Picker(appState.t("列名", "Column"), selection: $filterColumn) {
                    ForEach(columns) { col in
                        Text(col.name).tag(col.name)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Picker(appState.t("运算符", "Operator"), selection: $filterOperator) {
                    ForEach(FilterOperator.allCases, id: \.self) { op in
                        Text(op.rawValue).tag(op)
                    }
                }
                .labelsHidden()
                .frame(width: 115)

                if filterOperator.requiresValue {
                    TextField(appState.t("筛选值 (⌘F)...", "Filter value (⌘F)..."), text: $filterValue)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .focused($isFilterFocused)
                        .onSubmit {
                            applyFilter()
                        }
                }

                Button(appState.t("筛选", "Filter")) { applyFilter() }
                if activeFilter != nil {
                    Button(appState.t("清除", "Clear")) { clearFilter() }
                        .buttonStyle(.borderless)
                }
            }

            Spacer()

            if (result?.isEditable ?? false) && !appState.isReadOnlyEffective {
                Button {
                    showAddRowSheet = true
                } label: {
                    Label(appState.t("新增行", "Add Row"), systemImage: "plus")
                }
            }

            Button {
                showCellTransformBar.toggle()
            } label: {
                Label(appState.t("转换", "Transform"), systemImage: "wand.and.stars")
            }
            .disabled(result == nil || selectedRowIndex == nil || selectedCellColumn == nil)
            .help(appState.t("切换单元格数据转换器", "Toggle Cell Data Converter"))

            Button {
                showRowInspector.toggle()
            } label: {
                Label(appState.t("检查器", "Inspector"), systemImage: "sidebar.right")
            }
            .disabled(result == nil || selectedRowIndex == nil)
            .help(appState.t("查看并格式化当前选中行", "Inspect & Pretty-Print Selected Row"))

            Button {
                appState.openTableStructure(tableName, database: database)
            } label: {
                Label(appState.t("表结构", "Structure"), systemImage: "list.bullet.rectangle")
            }

            Menu {
                ForEach(ExportFormat.allCases, id: \.self) { fmt in
                    Button(appState.t("导出为 \(fmt.rawValue)...", "Export as \(fmt.rawValue)...")) {
                        exportResult(format: fmt)
                    }
                }
            } label: {
                Label(appState.t("导出", "Export"), systemImage: "square.and.arrow.up")
            }
            .disabled(result == nil)

            Button {
                Task { await loadData() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
            .help(appState.t("刷新数据 (⌘R)", "Refresh Data (⌘R)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var pendingChangesBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "pencil.circle.fill")
                .foregroundStyle(.orange)
            Text(appState.t("\(pendingChanges.totalChangeCount) 项待提交变更", "\(pendingChanges.totalChangeCount) pending change(s)"))
                .font(.callout.weight(.medium))

            Spacer()

            Button(appState.t("放弃修改", "Discard")) {
                pendingChanges.clear()
            }

            Button(appState.t("预览 SQL", "Preview SQL")) {
                preparePreviewSQL()
            }

            Button(appState.t("提交 (⌘S)", "Commit")) {
                Task { await commitPendingChanges() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private var paginationBar: some View {
        HStack(spacing: 12) {
            if let result {
                let start = pageIndex * pageSize + (result.rows.isEmpty ? 0 : 1)
                let end = pageIndex * pageSize + result.rows.count
                let usesEstimate = ((appState.activeProfile?.kind == .mysql || appState.activeProfile?.kind == .postgresql) && activeFilter == nil && exactTotalCount == nil)
                let displayedTotal = exactTotalCount ?? result.totalRowCount
                let totalText = displayedTotal.map { count -> String in
                    let prefix = usesEstimate ? "~" : ""
                    return appState.t(" / 共 \(prefix)\(count.formatted()) 行", " of \(prefix)\(count.formatted())")
                } ?? ""
                HStack(spacing: 4) {
                    Text(appState.t("第 \(start)–\(end) 行\(totalText)", "Rows \(start)–\(end)\(totalText)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if usesEstimate {
                        Button {
                            Task { await fetchExactRowCount() }
                        } label: {
                            if isCountingExact {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text(appState.t("精确计数", "Exact"))
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.borderless)
                        .help(appState.t("执行精确 SELECT COUNT(*)", "Run exact SELECT COUNT(*)"))
                    }
                }

                Text(String(format: "%.1f ms", result.executionTimeMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if !result.isEditable {
                    Text(appState.t("只读表格（无主键）", "Read-only grid (no primary key)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if appState.isReadOnlyEffective {
                    Text(appState.t("连接已锁定只读", "Connection locked read-only"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            Picker(appState.t("每页条数", "Page Size"), selection: $pageSize) {
                Text(appState.t("100 / 页", "100 / page")).tag(100)
                Text(appState.t("200 / 页", "200 / page")).tag(200)
                Text(appState.t("500 / 页", "500 / page")).tag(500)
                Text(appState.t("1000 / 页", "1000 / page")).tag(1000)
            }
            .labelsHidden()
            .frame(width: 110)
            .onChange(of: pageSize) { _, _ in
                pageIndex = 0
                Task { await loadData() }
            }

            Button {
                pageIndex = 0
                Task { await loadData() }
            } label: {
                Image(systemName: "chevron.left.to.line")
            }
            .disabled(pageIndex == 0 || isLoading)
            .help(appState.t("第一页", "First Page"))

            Button {
                pageIndex = max(0, pageIndex - 1)
                Task { await loadData() }
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(pageIndex == 0 || isLoading)
            .help(appState.t("上一页", "Previous Page"))

            Text(totalPagesText)
                .font(.caption.monospacedDigit())

            Button {
                pageIndex += 1
                Task { await loadData() }
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(isLoading || !hasNextPage)
            .help(appState.t("下一页", "Next Page"))

            if let lastPageIndex {
                Button {
                    pageIndex = lastPageIndex
                    Task { await loadData() }
                } label: {
                    Image(systemName: "chevron.right.to.line")
                }
                .disabled(isLoading || pageIndex >= lastPageIndex)
                .help(appState.t("最后一页", "Last Page"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var lastPageIndex: Int? {
        guard let total = exactTotalCount ?? result?.totalRowCount, total > 0 else { return nil }
        return max(0, Int((total - 1) / Int64(pageSize)))
    }

    private var totalPagesText: String {
        if let last = lastPageIndex {
            return appState.t("第 \(pageIndex + 1) / \(last + 1) 页", "Page \(pageIndex + 1) / \(last + 1)")
        }
        return appState.t("第 \(pageIndex + 1) 页", "Page \(pageIndex + 1)")
    }

    private var hasNextPage: Bool {
        guard let result else { return false }
        if let total = exactTotalCount ?? result.totalRowCount {
            return Int64((pageIndex + 1) * pageSize) < total
        }
        return result.rows.count == pageSize
    }

    private func loadData() async {
        guard let conn = appState.connection(for: database) else { return }
        persistTabState()
        isLoading = true
        localError = nil
        defer { isLoading = false }

        do {
            let fetched = try await conn.fetchTableData(
                database: database,
                table: tableName,
                page: PageRequest(offset: pageIndex * pageSize, limit: pageSize),
                sort: sortOrder,
                filter: activeFilter
            )
            result = fetched
            if !fetched.columns.isEmpty {
                columns = fetched.columns
                if filterColumn.isEmpty, let first = fetched.columns.first?.name {
                    filterColumn = first
                }
            }
        } catch {
            AppLogger.shared.error("TableDataView", "Failed to load \(tableName): \(error.localizedDescription)")
            localError = error.localizedDescription
        }
    }

    private func toggleSort(_ column: String) {
        if let current = sortOrder, current.column == column {
            if current.ascending {
                sortOrder = SortOrderToggle.descending(column)
            } else {
                sortOrder = nil
            }
        } else {
            sortOrder = TableSortOrder(column: column, ascending: true)
        }
        pageIndex = 0
        Task { await loadData() }
    }

    private func persistTabState() {
        appState.tableDataStates[tabID] = TableDataViewState(
            pageIndex: pageIndex,
            pageSize: pageSize,
            sortOrder: sortOrder,
            filterColumn: filterColumn,
            filterOperator: filterOperator,
            filterValue: filterValue,
            activeFilter: activeFilter
        )
    }

    private func fetchExactRowCount() async {
        guard let conn = appState.connection(for: database) else { return }
        isCountingExact = true
        defer { isCountingExact = false }
        let targetSchema = appState.activeProfile?.kind == .mysql ? database : nil
        let sql = conn.dialect.buildCountQuery(table: tableName, schema: targetSchema, filter: activeFilter)
        if let res = try? await conn.execute(sql: sql),
           let count = res.rows.first?.first?.int64Value {
            exactTotalCount = count
        }
    }

    private func filterByCellValue(column: String, value: CellValue) {
        filterColumn = column
        if value.isNull {
            filterOperator = .isNull
            filterValue = ""
        } else {
            filterOperator = .equals
            filterValue = value.displayText
        }
        applyFilter()
    }

    private func duplicateRow(_ rowIndex: Int) {
        guard let result, rowIndex >= 0, rowIndex < result.rows.count else { return }
        var defaults: [String: CellValue] = [:]
        for (idx, col) in result.columns.enumerated() where idx < result.rows[rowIndex].count {
            if !col.isPrimaryKey {
                defaults[col.name] = result.rows[rowIndex][idx]
            }
        }
        _ = pendingChanges.addInsert(defaults: defaults)
    }

    private func applyFilter() {
        guard !filterColumn.isEmpty else { return }
        exactTotalCount = nil
        if filterOperator.requiresValue && filterValue.isEmpty {
            activeFilter = nil
        } else {
            activeFilter = TableFilter(column: filterColumn, op: filterOperator, value: filterValue)
        }
        pageIndex = 0
        Task { await loadData() }
    }

    private func clearFilter() {
        filterValue = ""
        activeFilter = nil
        exactTotalCount = nil
        pageIndex = 0
        Task { await loadData() }
    }

    private func keyPairsForRow(_ rowIndex: Int) -> [KeyPair] {
        guard let result, rowIndex < result.rows.count else { return [] }
        return result.primaryKeyColumns.compactMap { pkCol in
            guard let colIdx = result.columns.firstIndex(where: { $0.name == pkCol }),
                  colIdx < result.rows[rowIndex].count else { return nil }
            return KeyPair(column: pkCol, value: result.rows[rowIndex][colIdx])
        }
    }

    private func stageCellEdit(rowIndex: Int, columnName: String, newValue: CellValue) {
        guard let result,
              rowIndex < result.rows.count,
              let colIdx = result.columns.firstIndex(where: { $0.name == columnName }),
              colIdx < result.rows[rowIndex].count else { return }
        let original = result.rows[rowIndex][colIdx]
        pendingChanges.setCellUpdate(
            rowIndex: rowIndex,
            column: columnName,
            newValue: newValue,
            originalValue: original,
            keyPairs: keyPairsForRow(rowIndex)
        )
    }

    private func stageToggleDelete(rowIndex: Int) {
        pendingChanges.toggleDelete(rowIndex: rowIndex, keyPairs: keyPairsForRow(rowIndex))
    }

    private func preparePreviewSQL() {
        guard let conn = appState.connection(for: database) else { return }
        do {
            let statements = try pendingChanges.buildSQLStatements(dialect: conn.dialect)
            previewSQLText = (["BEGIN TRANSACTION;"] + statements + ["COMMIT;"]).joined(separator: "\n")
            showSQLPreviewSheet = true
        } catch {
            localError = error.localizedDescription
        }
    }

    private func commitPendingChanges() async {
        guard let conn = appState.connection(for: database) else { return }
        do {
            let statements = try pendingChanges.buildSQLStatements(dialect: conn.dialect)
            guard !statements.isEmpty else { return }
            _ = try await conn.executeBatch(statements: statements, inTransaction: true)
            pendingChanges.clear()
            await loadData()
        } catch {
            localError = error.localizedDescription
        }
    }

    private func exportResult(format: ExportFormat) {
        guard let result, let conn = appState.connection(for: database) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(tableName).\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let content = ResultExporter.export(
                result: result,
                format: format,
                tableName: tableName,
                dialect: conn.dialect
            )
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

private enum SortOrderToggle {
    static func descending(_ column: String) -> TableSortOrder {
        TableSortOrder(column: column, ascending: false)
    }
}

private struct SQLPreviewSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let sql: String
    let onCommit: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("变更 SQL 预览", "SQL Change Preview"))
                .font(.headline)

            ScrollView {
                Text(sql)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

            HStack {
                Button(appState.t("复制 SQL", "Copy SQL")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(sql, forType: .string)
                }
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                Button(appState.t("执行并提交", "Execute & Commit")) {
                    Task {
                        await onCommit()
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 560, height: 360)
    }
}

private struct AddRowSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let tableName: String
    let columns: [ColumnMetadata]
    let onStageInsert: ([String: CellValue]) -> Void

    @State private var inputs: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("向 \(tableName) 插入新行", "Insert Row into \(tableName)"))
                .font(.headline)

            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(columns) { col in
                        GridRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(col.name)
                                    .font(.callout.weight(.medium))
                                Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 160, alignment: .leading)

                            TextField(
                                col.defaultValue.map { appState.t("默认值: \($0)", "Default: \($0)") } ?? (col.isNullable ? "NULL" : appState.t("必填", "Required")),
                                text: Binding(
                                    get: { inputs[col.name] ?? "" },
                                    set: { inputs[col.name] = $0 }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            HStack {
                Text(appState.t("留空将省略该列（使用 DEFAULT 或自增）。", "Leave blank to omit column (uses DEFAULT / AUTOINCREMENT)."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                Button(appState.t("暂存插入", "Stage Insert")) {
                    var values: [String: CellValue] = [:]
                    for col in columns {
                        if let raw = inputs[col.name], !raw.isEmpty {
                            values[col.name] = CellValue.fromUserInput(raw, hintType: col.declaredType)
                        }
                    }
                    onStageInsert(values)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 520, height: 420)
    }
}
