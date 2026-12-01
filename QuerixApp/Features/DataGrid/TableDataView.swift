import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuerixCore

struct TableDataView: View {
    @Environment(AppState.self) private var appState
    let tabID: UUID
    let database: String?
    let tableName: String

    @State private var result: QueryResult?
    @State private var columns: [ColumnMetadata] = []
    @State private var foreignKeys: [ForeignKeyMetadata] = []
    @State private var didLoadForeignKeys: Bool = false
    @State private var pendingChanges: PendingChangeSet
    @State private var sortOrders: [TableSortOrder] = []
    @State private var pageIndex: Int = 0
    @State private var pageSize: Int = 20
    @State private var exactTotalCount: Int64?
    @State private var isCountingExact: Bool = false
    @State private var hasRestoredTabState: Bool = false

    @State private var filterColumn: String = ""
    @State private var filterOperator: FilterOperator = .contains
    @State private var filterValue: String = ""
    @State private var filterSpec: TableFilterSpec = TableFilterSpec()
    @State private var rawWhereDraft: String = ""
    @State private var showRawWherePopover: Bool = false
    @FocusState private var isFilterFocused: Bool

    @State private var hiddenColumns: Set<String> = []
    @State private var pinnedColumns: [String] = []
    @State private var showColumnManagerPopover: Bool = false
    @State private var selectedRowIndices: [Int] = []

    @State private var isLoading: Bool = false
    @State private var activeLoadRequestID: UUID?
    @State private var isExportingFull: Bool = false
    @State private var localError: String?
    @State private var showSQLPreviewSheet: Bool = false
    @State private var previewSQLText: String = ""
    @State private var showAddRowSheet: Bool = false
    @State private var selectedRowIndex: Int?
    @State private var selectedCellColumn: String?
    @State private var showCellTransformBar: Bool = true
    @State private var showRowInspector: Bool = false
    @State private var quickLookCell: QuickLookTarget?
    @State private var fkPeekTarget: FKPeekTarget?
    @State private var fkPeekResult: QueryResult?
    @State private var isLoadingFKPeek: Bool = false
    @State private var isTransposeMode: Bool = false
    @State private var isDocumentTreeMode: Bool = false

    private struct QuickLookTarget: Identifiable {
        let id = UUID()
        let rowIndex: Int
        let column: ColumnMetadata
        let value: CellValue
        let isEditable: Bool
    }

    private struct FKPeekTarget: Identifiable {
        let id = UUID()
        let fk: ForeignKeyMetadata
        let value: CellValue
    }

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
            tableActionBar
            if !columns.isEmpty {
                Divider()
                filterBar
            }
            if !filterSpec.conditions.isEmpty || filterSpec.trimmedRawWhere != nil {
                Divider()
                activeFilterChipsBar
            }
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
                let displayedResult = pendingChanges.isEmpty ? appState.applyMaskingIfNeeded(result) : result
                HSplitView {
                    if isDocumentTreeMode {
                        MongoDocumentTreeView(result: displayedResult, language: appState.language)
                    } else if isTransposeMode {
                        TransposeGridView(
                            result: displayedResult,
                            language: appState.language,
                            onQuickLook: { rIdx, col, _ in
                                openQuickLook(rowIndex: rIdx, columnName: col.name)
                            }
                        )
                    } else {
                        FastDataGridView(
                            result: displayedResult,
                            pendingChanges: pendingChanges,
                            sortOrder: sortOrders.first,
                            sortOrders: sortOrders,
                            isEditable: gridEditable,
                            hiddenColumns: hiddenColumns,
                            pinnedColumns: pinnedColumns,
                            foreignKeys: foreignKeys,
                            rowHeight: appState.gridDensity.rowHeight,
                            fontSize: CGFloat(appState.gridFontSize),
                            onMultiSortColumn: { column, extend in
                                toggleSort(column, extend: extend)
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
                            onSelectionChanged: { rows, activeCol in
                                selectedRowIndices = rows
                                if let activeCol { selectedCellColumn = activeCol }
                            },
                            onSelectCell: { rowIdx, columnName in
                                selectedRowIndex = rowIdx
                                selectedCellColumn = columnName
                                showCellTransformBar = true
                            },
                            onQuickLookCell: { rowIdx, columnName in
                                openQuickLook(rowIndex: rowIdx, columnName: columnName)
                            },
                            onDuplicateRow: { rowIdx in
                                duplicateRow(rowIdx)
                            },
                            onFilterByValue: { columnName, value in
                                filterByCellValue(column: columnName, value: value)
                            },
                            onPeekForeignKey: { fk, value in
                                startFKPeek(fk: fk, value: value)
                            },
                            onJumpForeignKey: { fk, value in
                                jumpToForeignKey(fk: fk, value: value)
                            },
                            onTogglePinColumn: { colName in
                                togglePinColumn(colName)
                            },
                            onHideColumn: { colName in
                                hiddenColumns.insert(colName)
                                persistTabState()
                            },
                            dialect: appState.connection(for: database)?.dialect,
                            language: appState.language,
                            gridPersistenceKey: "\(appState.activeProfile?.id.uuidString ?? "conn"):\(database ?? "default"):\(tableName)",
                            onBatchPasteTSV: { startRow, startColumn, matrix in
                                applyBatchPasteTSV(startRow: startRow, startColumn: startColumn, matrix: matrix)
                            }
                        )
                    }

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
                    sortOrders = !saved.sortOrders.isEmpty ? saved.sortOrders : (saved.sortOrder.map { [$0] } ?? [])
                    filterColumn = saved.filterColumn
                    filterOperator = saved.filterOperator
                    filterValue = saved.filterValue
                    if !saved.filterSpec.isEmpty {
                        filterSpec = saved.filterSpec
                    } else if let legacy = saved.activeFilter {
                        filterSpec = TableFilterSpec(legacyFilter: legacy)
                    }
                    rawWhereDraft = filterSpec.rawWhere
                    hiddenColumns = saved.hiddenColumns
                    pinnedColumns = saved.pinnedColumns
                } else {
                    pageSize = appState.defaultTablePageSize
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
        .sheet(item: $quickLookCell) { target in
            CellQuickLookSheet(
                rowIndex: target.rowIndex,
                column: target.column,
                value: target.value,
                isEditable: target.isEditable,
                onApplyValue: target.isEditable ? { newVal in
                    stageCellEdit(rowIndex: target.rowIndex, columnName: target.column.name, newValue: newVal)
                } : nil
            )
        }
        .sheet(item: $fkPeekTarget) { target in
            ForeignKeyPeekSheet(
                fk: target.fk,
                value: target.value,
                result: fkPeekResult,
                isLoading: isLoadingFKPeek,
                onJump: {
                    fkPeekTarget = nil
                    jumpToForeignKey(fk: target.fk, value: target.value)
                }
            )
        }
    }

    private var tableActionBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "tablecells")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(tableName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.trailing, 4)

                    if (result?.isEditable ?? false) && !appState.isReadOnlyEffective {
                        Button {
                            showAddRowSheet = true
                        } label: {
                            Label(appState.t("新增行", "Add Row"), systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            appState.mockDataTarget = MockDataTarget(database: database, tableName: tableName)
                        } label: {
                            Label(appState.t("Mock", "Mock"), systemImage: "die.face.5")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(appState.t("批量生成模拟测试数据", "Generate Mock Test Rows"))

                        Divider().frame(height: 14)
                    }

                    Button {
                        showColumnManagerPopover.toggle()
                    } label: {
                        Label(
                            hiddenColumns.isEmpty && pinnedColumns.isEmpty
                                ? appState.t("列", "Cols")
                                : "\(columns.count - hiddenColumns.count)/\(columns.count)",
                            systemImage: "tablecolumns"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(columns.isEmpty)
                    .help(appState.t("列显示与冻结设置", "Column Visibility & Pinning"))
                    .popover(isPresented: $showColumnManagerPopover, arrowEdge: .bottom) {
                        columnManagerPopover
                    }

                    Button {
                        isTransposeMode.toggle()
                        if isTransposeMode { isDocumentTreeMode = false }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isTransposeMode ? .accentColor : .secondary)
                    .help(appState.t("行列转置视图（适合宽表）", "Transpose Record View (for wide tables)"))

                    Button {
                        isDocumentTreeMode.toggle()
                        if isDocumentTreeMode { isTransposeMode = false }
                    } label: {
                        Image(systemName: "curlybraces")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isDocumentTreeMode ? .purple : .secondary)
                    .help(appState.t("JSON / BSON 文档树视图", "JSON / BSON Document Tree View"))

                    Button {
                        appState.setMaskingEnabled(!appState.isMaskingEnabled)
                    } label: {
                        Image(systemName: appState.isMaskingEnabled ? "eye.slash.fill" : "eye")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(appState.isMaskingEnabled ? .orange : .secondary)
                    .help(appState.t("切换敏感字段本地脱敏", "Toggle Sensitive Column Masking"))

                    Button {
                        showCellTransformBar.toggle()
                    } label: {
                        Image(systemName: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(showCellTransformBar ? .accentColor : .secondary)
                    .disabled(result == nil || selectedRowIndex == nil || selectedCellColumn == nil)
                    .help(appState.t("切换单元格数据转换器", "Toggle Cell Data Converter"))

                    Button {
                        if let rowIdx = selectedRowIndex, let colName = selectedCellColumn {
                            openQuickLook(rowIndex: rowIdx, columnName: colName)
                        }
                    } label: {
                        Image(systemName: "viewfinder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(result == nil || selectedRowIndex == nil || selectedCellColumn == nil)
                    .help(appState.t("快速预览选中单元格（空格）", "Quick Look Selected Cell (Space)"))

                    Button {
                        showRowInspector.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(showRowInspector ? .accentColor : .secondary)
                    .disabled(result == nil || selectedRowIndex == nil)
                    .help(appState.t("查看并格式化当前选中行", "Inspect & Pretty-Print Selected Row"))
                }
            }

            Divider().frame(height: 14)

            HStack(spacing: 6) {
                Button {
                    appState.openTableStructure(tableName, database: database)
                } label: {
                    Label(appState.t("结构", "Structure"), systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Menu {
                    Section(appState.t("导出当前页", "Export Current Page")) {
                        ForEach(ExportFormat.allCases, id: \.self) { fmt in
                            Button(appState.t("导出当前页为 \(fmt.rawValue)...", "Export Page as \(fmt.rawValue)...")) {
                                exportResult(format: fmt)
                            }
                        }
                    }
                    Section(appState.t("导出整张表 (最多 5 万行)", "Export Full Table (up to 50k rows)")) {
                        ForEach(ExportFormat.allCases, id: \.self) { fmt in
                            Button(appState.t("导出整表为 \(fmt.rawValue)...", "Export Full Table as \(fmt.rawValue)...")) {
                                Task { await exportFullTable(format: fmt) }
                            }
                        }
                    }
                } label: {
                    if isExportingFull {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(appState.t("导出", "Export"), systemImage: "square.and.arrow.up")
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .disabled(result == nil || isExportingFull)

                Button {
                    Task { await loadData() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("r", modifiers: .command)
                .help(appState.t("刷新数据 (⌘R)", "Refresh Data (⌘R)"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Picker(appState.t("列名", "Column"), selection: $filterColumn) {
                ForEach(columns) { col in
                    Text(col.name).tag(col.name)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 130)

            Picker(appState.t("运算符", "Operator"), selection: $filterOperator) {
                ForEach(FilterOperator.allCases, id: \.self) { op in
                    Text(op.rawValue).tag(op)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 108)

            if filterOperator.requiresValue {
                TextField(appState.t("筛选值 (⌘F)...", "Filter value (⌘F)..."), text: $filterValue)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 210)
                    .focused($isFilterFocused)
                    .onSubmit {
                        applySingleQuickFilter()
                    }
            }

            Button(appState.t("筛选", "Filter")) { applySingleQuickFilter() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button {
                addQuickFilterCondition()
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.borderless)
            .help(appState.t("叠加一条筛选条件", "Add Condition to Multi-Filter"))
            .disabled(filterColumn.isEmpty || (filterOperator.requiresValue && filterValue.isEmpty))

            Button {
                rawWhereDraft = filterSpec.rawWhere
                showRawWherePopover.toggle()
            } label: {
                Text("WHERE")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(filterSpec.trimmedRawWhere == nil ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .popover(isPresented: $showRawWherePopover, arrowEdge: .bottom) {
                rawWherePopover
            }

            if !filterSpec.isEmpty || !filterSpec.conditions.isEmpty {
                Button(appState.t("清除筛选", "Clear")) { clearFilter() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    private var activeFilterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if filterSpec.conditions.count > 1 {
                    Picker("", selection: Binding(
                        get: { filterSpec.combinator },
                        set: { next in
                            filterSpec.combinator = next
                            pageIndex = 0
                            exactTotalCount = nil
                            Task { await loadData() }
                        }
                    )) {
                        Text("AND").tag(FilterCombinator.and)
                        Text("OR").tag(FilterCombinator.or)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 90)
                }

                ForEach(filterSpec.conditions) { cond in
                    HStack(spacing: 4) {
                        Button {
                            if let idx = filterSpec.conditions.firstIndex(where: { $0.id == cond.id }) {
                                filterSpec.conditions[idx].isEnabled.toggle()
                                pageIndex = 0
                                exactTotalCount = nil
                                Task { await loadData() }
                            }
                        } label: {
                            Image(systemName: cond.isEnabled ? "checkmark.circle.fill" : "circle")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)

                        Text("\(cond.column) \(cond.op.rawValue) \(cond.op.requiresValue ? cond.value : "")")
                            .font(.system(.caption2, design: .monospaced))
                            .strikethrough(!cond.isEnabled)

                        Button {
                            filterSpec.conditions.removeAll { $0.id == cond.id }
                            pageIndex = 0
                            exactTotalCount = nil
                            Task { await loadData() }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(cond.isEnabled ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1))
                    .foregroundStyle(cond.isEnabled ? Color.accentColor : .secondary)
                    .clipShape(Capsule())
                }

                if let raw = filterSpec.trimmedRawWhere {
                    HStack(spacing: 4) {
                        Text("WHERE \(raw)")
                            .font(.system(.caption2, design: .monospaced))
                            .lineLimit(1)
                        Button {
                            filterSpec.rawWhere = ""
                            rawWhereDraft = ""
                            pageIndex = 0
                            exactTotalCount = nil
                            Task { await loadData() }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.purple.opacity(0.14))
                    .foregroundStyle(Color.purple)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private var rawWherePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(appState.t("自定义 SQL WHERE 条件", "Custom SQL WHERE Clause"))
                .font(.headline)
            TextField(appState.t("例如：status = 'active' AND amount > 100", "e.g. status = 'active' AND amount > 100"), text: $rawWhereDraft, axis: .vertical)
                .font(.system(.callout, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            HStack {
                Button(appState.t("清空", "Clear")) {
                    rawWhereDraft = ""
                    filterSpec.rawWhere = ""
                    showRawWherePopover = false
                    pageIndex = 0
                    exactTotalCount = nil
                    Task { await loadData() }
                }
                Spacer()
                Button(appState.t("应用 WHERE", "Apply WHERE")) {
                    filterSpec.rawWhere = rawWhereDraft
                    showRawWherePopover = false
                    pageIndex = 0
                    exactTotalCount = nil
                    Task { await loadData() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(width: 360)
    }

    private var columnManagerPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(appState.t("列显示与固定（冻结到左侧）", "Columns Visibility & Pinning"))
                    .font(.headline)
                Spacer()
                Button(appState.t("全部重置", "Reset")) {
                    hiddenColumns.removeAll()
                    pinnedColumns.removeAll()
                    persistTabState()
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(columns) { col in
                        let isVisible = !hiddenColumns.contains(col.name)
                        let isPinned = pinnedColumns.contains(col.name)
                        HStack(spacing: 8) {
                            Toggle(isOn: Binding(
                                get: { isVisible },
                                set: { show in
                                    if show {
                                        hiddenColumns.remove(col.name)
                                    } else if columns.count - hiddenColumns.count > 1 {
                                        hiddenColumns.insert(col.name)
                                    }
                                    persistTabState()
                                }
                            )) {
                                Text(col.name)
                                    .font(.system(.callout, design: .monospaced))
                            }
                            .toggleStyle(.checkbox)

                            Spacer()

                            Button {
                                togglePinColumn(col.name)
                            } label: {
                                Image(systemName: isPinned ? "pin.fill" : "pin")
                                    .font(.caption)
                                    .foregroundStyle(isPinned ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(isPinned ? appState.t("取消固定", "Unpin") : appState.t("固定到左侧", "Pin Left"))
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 280)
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
                let usesEstimate = ((appState.activeProfile?.kind == .mysql || appState.activeProfile?.kind == .postgresql) && filterSpec.isEmpty && exactTotalCount == nil)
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

                if let activeCol = selectedCellColumn,
                   let stats = TableGridColumnStats.compute(
                       result: result,
                       columnName: activeCol,
                       rowIndices: selectedRowIndices.count > 1 ? selectedRowIndices : nil,
                       pendingChanges: pendingChanges
                   ) {
                    Text(statsSummaryText(stats, isSelectionSubset: selectedRowIndices.count > 1))
                        .font(.system(.caption2, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.1))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                        .lineLimit(1)
                }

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
                ForEach([20, 50, 100, 200, 500, 1000], id: \.self) { size in
                    Text(appState.t("\(size) / 页", "\(size) / page")).tag(size)
                }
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
        let requestID = UUID()
        activeLoadRequestID = requestID
        persistTabState()
        isLoading = true
        localError = nil
        defer {
            if activeLoadRequestID == requestID {
                activeLoadRequestID = nil
                isLoading = false
            }
        }

        do {
            let fetched = try await conn.fetchTableData(
                database: database,
                table: tableName,
                page: PageRequest(offset: pageIndex * pageSize, limit: pageSize),
                sorts: sortOrders,
                filterSpec: filterSpec
            )
            guard activeLoadRequestID == requestID else { return }
            result = fetched
            if !fetched.columns.isEmpty {
                columns = fetched.columns
                if filterColumn.isEmpty, let first = fetched.columns.first?.name {
                    filterColumn = first
                }
            }
            if !didLoadForeignKeys {
                if let desc = try? await conn.describeTable(database: database, table: tableName) {
                    guard activeLoadRequestID == requestID else { return }
                    foreignKeys = desc.foreignKeys
                    didLoadForeignKeys = true
                }
            }
        } catch {
            guard activeLoadRequestID == requestID else { return }
            AppLogger.shared.error("TableDataView", "Failed to load \(tableName): \(error.localizedDescription)")
            localError = error.localizedDescription
        }
    }

    private func toggleSort(_ column: String, extend: Bool) {
        if extend {
            if let idx = sortOrders.firstIndex(where: { $0.column == column }) {
                if sortOrders[idx].ascending {
                    sortOrders[idx].ascending = false
                } else {
                    sortOrders.remove(at: idx)
                }
            } else {
                sortOrders.append(TableSortOrder(column: column, ascending: true))
            }
        } else {
            if sortOrders.count == 1, sortOrders[0].column == column {
                if sortOrders[0].ascending {
                    sortOrders = [TableSortOrder(column: column, ascending: false)]
                } else {
                    sortOrders = []
                }
            } else {
                sortOrders = [TableSortOrder(column: column, ascending: true)]
            }
        }
        pageIndex = 0
        Task { await loadData() }
    }

    private func persistTabState() {
        appState.tableDataStates[tabID] = TableDataViewState(
            pageIndex: pageIndex,
            pageSize: pageSize,
            sortOrder: sortOrders.first,
            sortOrders: sortOrders,
            filterColumn: filterColumn,
            filterOperator: filterOperator,
            filterValue: filterValue,
            activeFilter: nil,
            filterSpec: filterSpec,
            hiddenColumns: hiddenColumns,
            pinnedColumns: pinnedColumns
        )
    }

    private func fetchExactRowCount() async {
        guard let conn = appState.connection(for: database) else { return }
        isCountingExact = true
        defer { isCountingExact = false }
        let targetSchema = appState.activeProfile?.kind == .mysql ? database : nil
        let sql = conn.dialect.buildCountQuery(table: tableName, schema: targetSchema, filterSpec: filterSpec)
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
        applySingleQuickFilter()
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

    private func applySingleQuickFilter() {
        guard !filterColumn.isEmpty else { return }
        exactTotalCount = nil
        if filterOperator.requiresValue && filterValue.isEmpty {
            filterSpec.conditions = []
        } else {
            filterSpec.conditions = [TableFilterCondition(column: filterColumn, op: filterOperator, value: filterValue)]
        }
        pageIndex = 0
        Task { await loadData() }
    }

    private func addQuickFilterCondition() {
        guard !filterColumn.isEmpty else { return }
        guard !filterOperator.requiresValue || !filterValue.isEmpty else { return }
        exactTotalCount = nil
        filterSpec.conditions.append(TableFilterCondition(column: filterColumn, op: filterOperator, value: filterValue))
        pageIndex = 0
        Task { await loadData() }
    }

    private func clearFilter() {
        filterValue = ""
        rawWhereDraft = ""
        filterSpec = TableFilterSpec()
        exactTotalCount = nil
        pageIndex = 0
        Task { await loadData() }
    }

    private func togglePinColumn(_ columnName: String) {
        if let idx = pinnedColumns.firstIndex(of: columnName) {
            pinnedColumns.remove(at: idx)
        } else {
            pinnedColumns.append(columnName)
        }
        persistTabState()
    }

    private func openQuickLook(rowIndex: Int, columnName: String) {
        guard let result,
              rowIndex >= 0, rowIndex < result.rows.count,
              let colIdx = result.columns.firstIndex(where: { $0.name == columnName }),
              colIdx < result.rows[rowIndex].count else { return }
        let colMeta = result.columns[colIdx]
        let value = pendingChanges.effectiveValue(rowIndex: rowIndex, column: columnName, original: result.rows[rowIndex][colIdx])
        let gridEditable = result.isEditable && !appState.isReadOnlyEffective && !pendingChanges.isRowMarkedForDelete(rowIndex)
        quickLookCell = QuickLookTarget(rowIndex: rowIndex, column: colMeta, value: value, isEditable: gridEditable)
    }

    private func startFKPeek(fk: ForeignKeyMetadata, value: CellValue) {
        fkPeekTarget = FKPeekTarget(fk: fk, value: value)
        fkPeekResult = nil
        isLoadingFKPeek = true
        Task {
            defer { isLoadingFKPeek = false }
            guard let conn = appState.connection(for: database) else { return }
            let targetSchema = (appState.activeProfile?.kind == .mysql) ? database : nil
            let qualified = conn.dialect.qualifiedTableName(table: fk.toTable, schema: targetSchema)
            let sql = "SELECT * FROM \(qualified) WHERE \(conn.dialect.quoteIdentifier(fk.toColumn)) = \(conn.dialect.formatLiteral(value)) LIMIT 5;"
            fkPeekResult = try? await conn.execute(sql: sql)
        }
    }

    private func jumpToForeignKey(fk: ForeignKeyMetadata, value: CellValue) {
        let filter = TableFilter(column: fk.toColumn, op: value.isNull ? .isNull : .equals, value: value.displayText)
        appState.openTableData(fk.toTable, database: database, initialFilter: filter)
    }

    private func statsSummaryText(_ stats: TableGridColumnStats, isSelectionSubset: Bool) -> String {
        let scope = isSelectionSubset
            ? appState.t("已选\(stats.rowCount)行", "Sel \(stats.rowCount)")
            : stats.columnName
        if let sum = stats.sum, let avg = stats.average, let minV = stats.minValue, let maxV = stats.maxValue {
            let fmt: (Double) -> String = { v in
                floor(v) == v ? String(format: "%.0f", v) : String(format: "%.2f", v)
            }
            return "\(scope): Σ \(fmt(sum)) · μ \(fmt(avg)) · [\(fmt(minV))..\(fmt(maxV))]"
        }
        return "\(scope): \(stats.nonNullCount)/\(stats.rowCount) non-null"
    }

    private func exportFullTable(format: ExportFormat) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(tableName)_full.\(format.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isExportingFull = true
        defer { isExportingFull = false }
        do {
            let count = try await appState.streamExportTableToURL(
                database: database,
                tableName: tableName,
                format: format,
                destinationURL: url
            )
            appState.statusMessage = appState.t("已流式导出 \(tableName)（共 \(count) 行）", "Stream-exported \(tableName) (\(count) rows)")
        } catch {
            localError = error.localizedDescription
        }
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

    private func applyBatchPasteTSV(startRow: Int, startColumn: String, matrix: [[String]]) {
        guard let result else { return }
        let visibleCols = result.columns.filter { !hiddenColumns.contains($0.name) }
        guard let startVisibleIdx = visibleCols.firstIndex(where: { $0.name == startColumn }) else { return }

        for (rOffset, pastedRow) in matrix.enumerated() {
            let targetRow = startRow + rOffset
            if targetRow < result.rows.count {
                for (cOffset, cellText) in pastedRow.enumerated() {
                    let vIdx = startVisibleIdx + cOffset
                    guard vIdx < visibleCols.count else { break }
                    let colMeta = visibleCols[vIdx]
                    let parsed = CellValue.fromUserInput(cellText, hintType: colMeta.declaredType)
                    stageCellEdit(rowIndex: targetRow, columnName: colMeta.name, newValue: parsed)
                }
            } else {
                var defaults: [String: CellValue] = [:]
                for col in result.columns {
                    defaults[col.name] = .null
                }
                for (cOffset, cellText) in pastedRow.enumerated() {
                    let vIdx = startVisibleIdx + cOffset
                    guard vIdx < visibleCols.count else { break }
                    let colMeta = visibleCols[vIdx]
                    defaults[colMeta.name] = CellValue.fromUserInput(cellText, hintType: colMeta.declaredType)
                }
                _ = pendingChanges.addInsert(defaults: defaults)
            }
        }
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
            let runCommit = {
                Task {
                    do {
                        let affected = try await conn.executeBatch(statements: statements, inTransaction: true)
                        await appState.recordWriteAudit(
                            database: database,
                            sql: statements.joined(separator: "\n"),
                            affectedRows: affected,
                            succeeded: true,
                            errorMessage: nil
                        )
                        pendingChanges.clear()
                        await loadData()
                    } catch {
                        localError = error.localizedDescription
                    }
                }
            }
            if appState.activeProfile?.environment == .production {
                appState.requestDangerConfirmationIfNeeded(for: statements) {
                    runCommit()
                }
            } else {
                let affected = try await conn.executeBatch(statements: statements, inTransaction: true)
                await appState.recordWriteAudit(
                    database: database,
                    sql: statements.joined(separator: "\n"),
                    affectedRows: affected,
                    succeeded: true,
                    errorMessage: nil
                )
                pendingChanges.clear()
                await loadData()
            }
        } catch {
            localError = error.localizedDescription
        }
    }

    private func exportResult(format: ExportFormat) {
        guard let result, let conn = appState.connection(for: database) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(tableName).\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let data = ResultExporter.exportData(
                result: result,
                format: format,
                tableName: tableName,
                primaryKeys: result.primaryKeyColumns,
                dialect: conn.dialect,
                kind: conn.profile.kind
            )
            try? data.write(to: url, options: .atomic)
        }
    }
}

private struct ForeignKeyPeekSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let fk: ForeignKeyMetadata
    let value: CellValue
    let result: QueryResult?
    let isLoading: Bool
    let onJump: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    appState.t("外键关联预览：\(fk.toTable).\(fk.toColumn) = \(value.displayText)", "FK Peek: \(fk.toTable).\(fk.toColumn) = \(value.displayText)"),
                    systemImage: "link"
                )
                .font(.headline)
                Spacer()
                Button(appState.t("在数据页打开", "Open in Tab")) {
                    onJump()
                }
                .buttonStyle(.borderedProminent)
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if isLoading {
                Spacer()
                HStack {
                    Spacer()
                    ProgressView(appState.t("正在查询关联记录...", "Fetching referenced row..."))
                    Spacer()
                }
                Spacer()
            } else if let result, !result.rows.isEmpty {
                FastDataGridView(
                    result: result,
                    pendingChanges: nil,
                    sortOrder: nil,
                    isEditable: false,
                    onEditCell: nil,
                    onToggleDeleteRow: nil,
                    language: appState.language
                )
            } else {
                ContentUnavailableView(
                    appState.t("未找到关联记录", "No Referenced Row Found"),
                    systemImage: "tray",
                    description: Text("\(fk.toTable).\(fk.toColumn) = \(value.displayText)")
                )
            }
        }
        .padding()
        .frame(width: 680, height: 340)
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
