import SwiftUI
import AppKit
import QuerixCore

struct FastDataGridView: NSViewRepresentable {
    let result: QueryResult
    let pendingChanges: PendingChangeSet?
    let sortOrders: [TableSortOrder]
    let isEditable: Bool
    var hiddenColumns: Set<String> = []
    var pinnedColumns: [String] = []
    var foreignKeys: [ForeignKeyMetadata] = []
    var rowHeight: CGFloat = 24
    var fontSize: CGFloat = 12
    let onSortColumn: ((_ column: String, _ extendMultiSort: Bool) -> Void)?
    let onEditCell: ((_ rowIndex: Int, _ columnName: String, _ newValue: CellValue) -> Void)?
    let onToggleDeleteRow: ((_ rowIndex: Int) -> Void)?
    var onSelectRow: ((Int?) -> Void)? = nil
    var onSelectionChanged: ((_ selectedRows: [Int], _ activeColumn: String?) -> Void)? = nil
    var onSelectCell: ((_ rowIndex: Int, _ columnName: String) -> Void)? = nil
    var onQuickLookCell: ((_ rowIndex: Int, _ columnName: String) -> Void)? = nil
    var onDuplicateRow: ((_ rowIndex: Int) -> Void)? = nil
    var onFilterByValue: ((_ columnName: String, _ value: CellValue) -> Void)? = nil
    var onPeekForeignKey: ((_ fk: ForeignKeyMetadata, _ value: CellValue) -> Void)? = nil
    var onJumpForeignKey: ((_ fk: ForeignKeyMetadata, _ value: CellValue) -> Void)? = nil
    var onTogglePinColumn: ((_ columnName: String) -> Void)? = nil
    var onHideColumn: ((_ columnName: String) -> Void)? = nil
    var dialect: (any SQLDialect)? = nil
    var language: AppLanguage = .zhHans
    var gridPersistenceKey: String? = nil
    var onBatchPasteTSV: ((_ startRow: Int, _ startColumn: String, _ matrix: [[String]]) -> Void)? = nil

    init(
        result: QueryResult,
        pendingChanges: PendingChangeSet?,
        sortOrder: TableSortOrder?,
        sortOrders: [TableSortOrder] = [],
        isEditable: Bool,
        hiddenColumns: Set<String> = [],
        pinnedColumns: [String] = [],
        foreignKeys: [ForeignKeyMetadata] = [],
        rowHeight: CGFloat = 24,
        fontSize: CGFloat = 12,
        onSortColumn: ((String) -> Void)? = nil,
        onMultiSortColumn: ((_ column: String, _ extendMultiSort: Bool) -> Void)? = nil,
        onEditCell: ((_ rowIndex: Int, _ columnName: String, _ newValue: CellValue) -> Void)?,
        onToggleDeleteRow: ((_ rowIndex: Int) -> Void)?,
        onSelectRow: ((Int?) -> Void)? = nil,
        onSelectionChanged: ((_ selectedRows: [Int], _ activeColumn: String?) -> Void)? = nil,
        onSelectCell: ((_ rowIndex: Int, _ columnName: String) -> Void)? = nil,
        onQuickLookCell: ((_ rowIndex: Int, _ columnName: String) -> Void)? = nil,
        onDuplicateRow: ((_ rowIndex: Int) -> Void)? = nil,
        onFilterByValue: ((_ columnName: String, _ value: CellValue) -> Void)? = nil,
        onPeekForeignKey: ((_ fk: ForeignKeyMetadata, _ value: CellValue) -> Void)? = nil,
        onJumpForeignKey: ((_ fk: ForeignKeyMetadata, _ value: CellValue) -> Void)? = nil,
        onTogglePinColumn: ((_ columnName: String) -> Void)? = nil,
        onHideColumn: ((_ columnName: String) -> Void)? = nil,
        dialect: (any SQLDialect)? = nil,
        language: AppLanguage = .zhHans,
        gridPersistenceKey: String? = nil,
        onBatchPasteTSV: ((_ startRow: Int, _ startColumn: String, _ matrix: [[String]]) -> Void)? = nil
    ) {
        self.result = result
        self.pendingChanges = pendingChanges
        self.sortOrders = !sortOrders.isEmpty ? sortOrders : (sortOrder.map { [$0] } ?? [])
        self.isEditable = isEditable
        self.hiddenColumns = hiddenColumns
        self.pinnedColumns = pinnedColumns
        self.foreignKeys = foreignKeys
        self.rowHeight = rowHeight
        self.fontSize = fontSize
        self.onSortColumn = onMultiSortColumn ?? onSortColumn.map { cb in { col, _ in cb(col) } }
        self.onEditCell = onEditCell
        self.onToggleDeleteRow = onToggleDeleteRow
        self.onSelectRow = onSelectRow
        self.onSelectionChanged = onSelectionChanged
        self.onSelectCell = onSelectCell
        self.onQuickLookCell = onQuickLookCell
        self.onDuplicateRow = onDuplicateRow
        self.onFilterByValue = onFilterByValue
        self.onPeekForeignKey = onPeekForeignKey
        self.onJumpForeignKey = onJumpForeignKey
        self.onTogglePinColumn = onTogglePinColumn
        self.onHideColumn = onHideColumn
        self.dialect = dialect
        self.language = language
        self.gridPersistenceKey = gridPersistenceKey
        self.onBatchPasteTSV = onBatchPasteTSV
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .controlBackgroundColor

        let tableView = DataGridTableView()
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsMultipleSelection = true
        tableView.rowHeight = rowHeight
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.headerView = NSTableHeaderView()

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.onCellClicked = { [weak coordinator = context.coordinator] row, col in
            coordinator?.handleCellClick(row: row, tableColumnIndex: col)
        }
        tableView.onCopyRequested = { [weak coordinator = context.coordinator] in
            coordinator?.copyHighlightedCellOrRow() ?? false
        }
        tableView.onPasteRequested = { [weak coordinator = context.coordinator] in
            coordinator?.handlePasteFromClipboard() ?? false
        }
        tableView.onQuickLookRequested = { [weak coordinator = context.coordinator] in
            coordinator?.triggerQuickLookForHighlightedCell() ?? false
        }

        let menu = NSMenu()
        menu.delegate = context.coordinator
        tableView.menu = menu

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.syncIfNeeded(with: self)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.syncIfNeeded(with: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
        private static let rowNumFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        private static let regularCellFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        private static let blobCellFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        private static let italicNullFont = NSFontManager.shared.convert(
            NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            toHaveTrait: .italicFontMask
        )
        private static let dirtyBackgroundColor = NSColor.systemOrange.withAlphaComponent(0.14)
        private static let deletedBackgroundColor = NSColor.systemRed.withAlphaComponent(0.12)
        private static let maxPreviewChars = 512

        var parent: FastDataGridView
        weak var tableView: NSTableView?

        private var lastResultID: UUID?
        private var lastPendingChanges: PendingChangeSet?
        private var lastSortOrders: [TableSortOrder] = []
        private var lastIsEditable: Bool?
        private var lastHiddenColumns: Set<String> = []
        private var lastPinnedColumns: [String] = []
        private var lastRowHeight: CGFloat = 24
        private var lastFontSize: CGFloat = 12
        private var currentColumnSignature: [String] = []
        private var columnIndexByName: [String: Int] = [:]
        private var foreignKeyByColumn: [String: ForeignKeyMetadata] = [:]
        private var highlightedCell: (row: Int, colID: String)?

        init(parent: FastDataGridView) {
            self.parent = parent
        }

        private func orderedVisibleColumns(from columns: [ColumnMetadata], hidden: Set<String>, pinned: [String]) -> [ColumnMetadata] {
            let visible = columns.filter { !hidden.contains($0.name) }
            let pinRank = Dictionary(uniqueKeysWithValues: pinned.enumerated().map { ($0.element, $0.offset) })
            let leading = visible.filter { pinRank[$0.name] != nil }
                .sorted { (pinRank[$0.name] ?? 0) < (pinRank[$1.name] ?? 0) }
            let trailing = visible.filter { pinRank[$0.name] == nil }
            return leading + trailing
        }

        func syncIfNeeded(with newParent: FastDataGridView) {
            self.parent = newParent
            guard let tableView else { return }

            foreignKeyByColumn = [:]
            for foreignKey in newParent.foreignKeys where foreignKeyByColumn[foreignKey.fromColumn] == nil {
                foreignKeyByColumn[foreignKey.fromColumn] = foreignKey
            }

            let resultChanged = lastResultID != newParent.result.id
            let changesChanged = lastPendingChanges != newParent.pendingChanges
            let sortChanged = lastSortOrders != newParent.sortOrders
            let editableChanged = lastIsEditable != newParent.isEditable
            let visibilityChanged = lastHiddenColumns != newParent.hiddenColumns || lastPinnedColumns != newParent.pinnedColumns
            let styleChanged = lastRowHeight != newParent.rowHeight || lastFontSize != newParent.fontSize

            if styleChanged {
                tableView.rowHeight = newParent.rowHeight
            }

            guard resultChanged || changesChanged || sortChanged || editableChanged || visibilityChanged || styleChanged else {
                return
            }

            if resultChanged || visibilityChanged {
                var idxMap: [String: Int] = [:]
                idxMap.reserveCapacity(newParent.result.columns.count)
                for (index, col) in newParent.result.columns.enumerated() {
                    idxMap[col.name] = index
                }
                columnIndexByName = idxMap

                let displayCols = orderedVisibleColumns(
                    from: newParent.result.columns,
                    hidden: newParent.hiddenColumns,
                    pinned: newParent.pinnedColumns
                )
                let signature = displayCols.map { "\($0.name)|\($0.isPrimaryKey)|\(newParent.pinnedColumns.contains($0.name))|\(foreignKeyByColumn[$0.name] != nil)" }
                if signature != currentColumnSignature {
                    for existing in tableView.tableColumns {
                        tableView.removeTableColumn(existing)
                    }

                    let rowNumCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("__row_num__"))
                    rowNumCol.title = "#"
                    rowNumCol.width = 48
                    rowNumCol.minWidth = 36
                    rowNumCol.maxWidth = 80
                    tableView.addTableColumn(rowNumCol)

                    for col in displayCols {
                        let colIndex = idxMap[col.name] ?? 0
                        let tableCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.name))
                        tableCol.title = headerTitle(
                            for: col,
                            sortOrders: newParent.sortOrders,
                            isPinned: newParent.pinnedColumns.contains(col.name),
                            hasFK: foreignKeyByColumn[col.name] != nil
                        )
                        tableCol.width = estimatedColumnWidth(for: colIndex, column: col, result: newParent.result)
                        tableCol.minWidth = 60
                        tableCol.headerToolTip = "\(col.name) (\(col.declaredType.isEmpty ? "ANY" : col.declaredType))"
                        tableView.addTableColumn(tableCol)
                    }
                    currentColumnSignature = signature
                } else if sortChanged {
                    updateHeaderTitles(in: tableView, with: newParent)
                }

                tableView.reloadData()
            } else {
                if sortChanged {
                    updateHeaderTitles(in: tableView, with: newParent)
                }
                if changesChanged || editableChanged || styleChanged {
                    let visibleRows = tableView.rows(in: tableView.visibleRect)
                    let rowIndexes = visibleRows.length > 0
                        ? IndexSet(integersIn: visibleRows.location..<(visibleRows.location + visibleRows.length))
                        : IndexSet(integersIn: 0..<tableView.numberOfRows)
                    let colIndexes = IndexSet(integersIn: 0..<tableView.numberOfColumns)
                    tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: colIndexes)
                }
            }

            lastResultID = newParent.result.id
            lastPendingChanges = newParent.pendingChanges
            lastSortOrders = newParent.sortOrders
            lastIsEditable = newParent.isEditable
            lastHiddenColumns = newParent.hiddenColumns
            lastPinnedColumns = newParent.pinnedColumns
            lastRowHeight = newParent.rowHeight
            lastFontSize = newParent.fontSize
        }

        private func estimatedColumnWidth(for colIndex: Int, column: ColumnMetadata, result: QueryResult) -> CGFloat {
            if let pKey = parent.gridPersistenceKey,
               let saved = UserDefaults.standard.dictionary(forKey: "querix.colwidths.\(pKey)") as? [String: Double],
               let stored = saved[column.name],
               stored >= 40 && stored <= 900 {
                return CGFloat(stored)
            }
            var maxChars = column.name.count + (column.isPrimaryKey ? 3 : 0) + 2
            let sampleCount = min(result.rows.count, 50)
            for rowIdx in 0..<sampleCount where colIndex < result.rows[rowIdx].count {
                let len = result.rows[rowIdx][colIndex].displayText.prefix(40).count
                if len > maxChars { maxChars = len }
            }
            return max(72, min(320, CGFloat(maxChars) * 8.2 + 24))
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let pKey = parent.gridPersistenceKey,
                  let col = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
            let colName = col.identifier.rawValue
            guard colName != "__row_num__" else { return }
            var map = (UserDefaults.standard.dictionary(forKey: "querix.colwidths.\(pKey)") as? [String: Double]) ?? [:]
            map[colName] = Double(col.width)
            UserDefaults.standard.set(map, forKey: "querix.colwidths.\(pKey)")
        }

        func handlePasteFromClipboard() -> Bool {
            guard parent.isEditable,
                  let cb = parent.onBatchPasteTSV,
                  let raw = NSPasteboard.general.string(forType: .string),
                  !raw.isEmpty else {
                return false
            }
            let startRow = highlightedCell?.row ?? max(0, tableView?.selectedRow ?? 0)
            let startCol = highlightedCell?.colID ?? parent.result.columns.first?.name ?? ""
            guard !startCol.isEmpty else { return false }

            var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            let matrix = lines.map { $0.components(separatedBy: "\t") }
            guard !matrix.isEmpty else { return false }
            cb(startRow, startCol, matrix)
            return true
        }

        private func updateHeaderTitles(in tableView: NSTableView, with newParent: FastDataGridView) {
            for tableCol in tableView.tableColumns where tableCol.identifier.rawValue != "__row_num__" {
                let colName = tableCol.identifier.rawValue
                if let colIdx = columnIndexByName[colName], colIdx < newParent.result.columns.count {
                    tableCol.title = headerTitle(
                        for: newParent.result.columns[colIdx],
                        sortOrders: newParent.sortOrders,
                        isPinned: newParent.pinnedColumns.contains(colName),
                        hasFK: foreignKeyByColumn[colName] != nil
                    )
                }
            }
        }

        private func headerTitle(for col: ColumnMetadata, sortOrders: [TableSortOrder], isPinned: Bool, hasFK: Bool) -> String {
            let pinPrefix = isPinned ? "📌 " : ""
            let pkPrefix = col.isPrimaryKey ? "🔑 " : (hasFK ? "🔗 " : "")
            let sortSuffix: String
            if let idx = sortOrders.firstIndex(where: { $0.column == col.name }) {
                let order = sortOrders[idx]
                let arrow = order.ascending ? "▲" : "▼"
                sortSuffix = sortOrders.count > 1 ? " \(arrow)\(idx + 1)" : " \(arrow)"
            } else {
                sortSuffix = ""
            }
            return "\(pinPrefix)\(pkPrefix)\(col.name)\(sortSuffix)"
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.result.rows.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < parent.result.rows.count else { return nil }
            let colIdentifier = tableColumn.identifier.rawValue

            if colIdentifier == "__row_num__" {
                let id = NSUserInterfaceItemIdentifier("RowNumCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
                    ?? makeTextCellView(identifier: id, width: tableColumn.width, editable: false)
                if let tf = cell.textField {
                    tf.stringValue = "\(row + 1)"
                    tf.alignment = .right
                    tf.font = Self.rowNumFont
                    let markedDelete = parent.pendingChanges?.isRowMarkedForDelete(row) ?? false
                    tf.textColor = markedDelete ? .systemRed : .secondaryLabelColor
                }
                return cell
            }

            guard let colIdx = columnIndexByName[colIdentifier],
                  colIdx < parent.result.rows[row].count else {
                return nil
            }

            let originalVal = parent.result.rows[row][colIdx]
            let effectiveVal = parent.pendingChanges?.effectiveValue(
                rowIndex: row,
                column: colIdentifier,
                original: originalVal
            ) ?? originalVal
            let isDirty = parent.pendingChanges?.isCellDirty(rowIndex: row, column: colIdentifier) ?? false
            let isDeletedRow = parent.pendingChanges?.isRowMarkedForDelete(row) ?? false

            let canEditCell = parent.isEditable && !isDeletedRow && {
                if case .blob = effectiveVal { return false }
                return true
            }()

            let id = NSUserInterfaceItemIdentifier("DataCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
                ?? makeTextCellView(identifier: id, width: tableColumn.width, editable: true)

            if let tf = cell.textField {
                tf.tag = (row << 16) | (colIdx & 0xFFFF)
                tf.isEditable = canEditCell
                tf.delegate = canEditCell ? self : nil
                tf.alignment = .left

                if effectiveVal.isNull {
                    tf.stringValue = "NULL"
                    tf.font = NSFontManager.shared.convert(
                        NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular),
                        toHaveTrait: .italicFontMask
                    )
                    tf.textColor = .tertiaryLabelColor
                } else if case .blob(let data) = effectiveVal {
                    tf.stringValue = "<BLOB \(data.count) B>"
                    tf.font = NSFont.monospacedSystemFont(ofSize: max(10, parent.fontSize - 1), weight: .medium)
                    tf.textColor = .systemPurple
                } else {
                    tf.stringValue = previewText(for: effectiveVal)
                    tf.font = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
                    tf.textColor = isDeletedRow ? .systemRed : (isDirty ? .systemOrange : .labelColor)
                }

                if isDeletedRow {
                    tf.drawsBackground = true
                    tf.backgroundColor = Self.deletedBackgroundColor
                } else if isDirty {
                    tf.drawsBackground = true
                    tf.backgroundColor = Self.dirtyBackgroundColor
                } else {
                    tf.drawsBackground = false
                }

                let isHighlighted = highlightedCell?.row == row && highlightedCell?.colID == colIdentifier
                if isHighlighted {
                    tf.layer?.cornerRadius = 3
                    tf.layer?.borderWidth = 1.5
                    tf.layer?.borderColor = NSColor.controlAccentColor.cgColor
                } else if tf.layer?.borderWidth != 0 {
                    tf.layer?.borderWidth = 0
                    tf.layer?.borderColor = nil
                }
            }

            return cell
        }

        private func previewText(for value: CellValue) -> String {
            let full = value.displayText
            if full.count <= Self.maxPreviewChars {
                return full
            }
            return String(full.prefix(Self.maxPreviewChars)) + "…"
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            let colID = tableColumn.identifier.rawValue
            guard colID != "__row_num__" else { return }
            let extend = NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)
            parent.onSortColumn?(colID, extend)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let tableView else { return }
            let row = tableView.selectedRow
            parent.onSelectRow?(row >= 0 ? row : nil)
            let rows = Array(tableView.selectedRowIndexes).sorted()
            parent.onSelectionChanged?(rows, highlightedCell?.colID)
        }

        func handleCellClick(row: Int, tableColumnIndex: Int) {
            guard let tableView,
                  row >= 0, row < parent.result.rows.count,
                  tableColumnIndex >= 0, tableColumnIndex < tableView.tableColumns.count else { return }
            let colID = tableView.tableColumns[tableColumnIndex].identifier.rawValue
            if colID == "__row_num__" || tableView.selectedRowIndexes.count > 1 {
                clearHighlightedCell(in: tableView)
                let rows = Array(tableView.selectedRowIndexes).sorted()
                parent.onSelectionChanged?(rows.isEmpty ? [row] : rows, colID == "__row_num__" ? nil : colID)
                return
            }
            guard columnIndexByName[colID] != nil else { return }
            updateHighlightedCell(row: row, colID: colID, in: tableView)
            parent.onSelectCell?(row, colID)
            let rows = Array(tableView.selectedRowIndexes).sorted()
            parent.onSelectionChanged?(rows.isEmpty ? [row] : rows, colID)
        }

        private func clearHighlightedCell(in tableView: NSTableView) {
            guard let previous = highlightedCell else { return }
            highlightedCell = nil
            if previous.row >= 0, previous.row < tableView.numberOfRows {
                let cols = IndexSet(integersIn: 0..<tableView.numberOfColumns)
                tableView.reloadData(forRowIndexes: IndexSet([previous.row]), columnIndexes: cols)
            }
        }

        func triggerQuickLookForHighlightedCell() -> Bool {
            guard let cell = highlightedCell else { return false }
            parent.onQuickLookCell?(cell.row, cell.colID)
            return true
        }

        private func updateHighlightedCell(row: Int, colID: String, in tableView: NSTableView) {
            let previous = highlightedCell
            highlightedCell = (row, colID)
            var rowsToReload = IndexSet([row])
            if let prev = previous, prev.row >= 0, prev.row < tableView.numberOfRows {
                rowsToReload.insert(prev.row)
            }
            let cols = IndexSet(integersIn: 0..<tableView.numberOfColumns)
            tableView.reloadData(forRowIndexes: rowsToReload, columnIndexes: cols)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            // Populate the full untruncated string when the user enters inline editing.
            guard let tf = obj.object as? NSTextField else { return }
            let row = tf.tag >> 16
            let colIdx = tf.tag & 0xFFFF
            guard row >= 0, row < parent.result.rows.count,
                  colIdx >= 0, colIdx < parent.result.columns.count else { return }
            let colName = parent.result.columns[colIdx].name
            if let tableView {
                updateHighlightedCell(row: row, colID: colName, in: tableView)
            }
            parent.onSelectCell?(row, colName)
            let val = parent.pendingChanges?.effectiveValue(
                rowIndex: row,
                column: colName,
                original: parent.result.rows[row][colIdx]
            ) ?? parent.result.rows[row][colIdx]
            tf.stringValue = val.isNull ? "NULL" : val.editableString
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            let row = tf.tag >> 16
            let colIdx = tf.tag & 0xFFFF
            guard row >= 0, row < parent.result.rows.count,
                  colIdx >= 0, colIdx < parent.result.columns.count else { return }

            let colMeta = parent.result.columns[colIdx]
            let parsed = CellValue.fromUserInput(tf.stringValue, hintType: colMeta.declaredType)
            parent.onEditCell?(row, colMeta.name, parsed)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let clickedRow = tableView.clickedRow
            let clickedCol = tableView.clickedColumn
            guard clickedRow >= 0, clickedRow < parent.result.rows.count else { return }

            if clickedCol >= 0 && clickedCol < tableView.tableColumns.count {
                let colID = tableView.tableColumns[clickedCol].identifier.rawValue
                if colID != "__row_num__",
                   let dataColIdx = columnIndexByName[colID],
                   dataColIdx < parent.result.columns.count,
                   dataColIdx < parent.result.rows[clickedRow].count {
                    let colMeta = parent.result.columns[dataColIdx]
                    let cellValue = parent.pendingChanges?.effectiveValue(
                        rowIndex: clickedRow,
                        column: colMeta.name,
                        original: parent.result.rows[clickedRow][dataColIdx]
                    ) ?? parent.result.rows[clickedRow][dataColIdx]

                    parent.onSelectCell?(clickedRow, colMeta.name)

                    let lang = parent.language
                    if parent.onQuickLookCell != nil {
                        let quickLookItem = NSMenuItem(
                            title: lang.t("快速查看单元格 (空格)...", "Quick Look Cell (Space)..."),
                            action: #selector(quickLookClickedCell(_:)),
                            keyEquivalent: ""
                        )
                        quickLookItem.target = self
                        quickLookItem.representedObject = (clickedRow, colMeta.name)
                        menu.addItem(quickLookItem)
                    }

                    if let fk = foreignKeyByColumn[colMeta.name], !cellValue.isNull {
                        if parent.onPeekForeignKey != nil {
                            let peekItem = NSMenuItem(
                                title: lang.t("预览外键行 (\(fk.toTable).\(fk.toColumn))...", "Peek FK Row (\(fk.toTable).\(fk.toColumn))..."),
                                action: #selector(peekClickedForeignKey(_:)),
                                keyEquivalent: ""
                            )
                            peekItem.target = self
                            peekItem.representedObject = (fk, cellValue)
                            menu.addItem(peekItem)
                        }
                        if parent.onJumpForeignKey != nil {
                            let jumpItem = NSMenuItem(
                                title: lang.t("跳转到关联表 \(fk.toTable)", "Jump to \(fk.toTable)"),
                                action: #selector(jumpClickedForeignKey(_:)),
                                keyEquivalent: ""
                            )
                            jumpItem.target = self
                            jumpItem.representedObject = (fk, cellValue)
                            menu.addItem(jumpItem)
                        }
                        menu.addItem(.separator())
                    }

                    let copyCell = NSMenuItem(title: lang.t("复制单元格值", "Copy Cell Value"), action: #selector(copyClickedCell(_:)), keyEquivalent: "")
                    copyCell.target = self
                    copyCell.representedObject = cellValue.displayText
                    menu.addItem(copyCell)

                    let multiRowsForCol = targetRowIndices(clickedRow: clickedRow)
                    if multiRowsForCol.count > 1 {
                        let colValuesText = multiRowsForCol.map { rIdx -> String in
                            let val = parent.pendingChanges?.effectiveValue(
                                rowIndex: rIdx,
                                column: colMeta.name,
                                original: parent.result.rows[rIdx][dataColIdx]
                            ) ?? parent.result.rows[rIdx][dataColIdx]
                            return val.displayText
                        }.joined(separator: "\n")
                        let copyMultiCol = NSMenuItem(
                            title: lang.t("复制选中 \(multiRowsForCol.count) 行该列值", "Copy \(multiRowsForCol.count) Values in '\(colMeta.name)'"),
                            action: #selector(copyClickedCell(_:)),
                            keyEquivalent: ""
                        )
                        copyMultiCol.target = self
                        copyMultiCol.representedObject = colValuesText
                        menu.addItem(copyMultiCol)
                    }

                    if parent.onFilterByValue != nil {
                        let filterItem = NSMenuItem(
                            title: cellValue.isNull
                                ? lang.t("筛选：\(colMeta.name) IS NULL", "Filter: \(colMeta.name) IS NULL")
                                : lang.t("按值筛选 (= \(String(cellValue.displayText.prefix(24))))", "Filter by Value (= \(String(cellValue.displayText.prefix(24))))"),
                            action: #selector(filterByClickedValue(_:)),
                            keyEquivalent: ""
                        )
                        filterItem.target = self
                        filterItem.representedObject = (colMeta.name, cellValue)
                        menu.addItem(filterItem)
                    }

                    let analysis = CellDataTransformer.analyze(cellValue, columnHintType: colMeta.declaredType)
                    if !analysis.targets.isEmpty {
                        let transformItem = NSMenuItem(title: lang.t("转换（\(lang.localized(analysis.primaryKind))）", "Transform (\(analysis.primaryKind.rawValue))"), action: nil, keyEquivalent: "")
                        let subMenu = NSMenu()
                        let detectedList = analysis.detectedKinds.map { lang.localized($0) }.joined(separator: " · ")
                        let header = NSMenuItem(title: lang.t("识别类型：\(detectedList)", "Detected: \(analysis.detectedKinds.map(\.rawValue).joined(separator: " · "))"), action: nil, keyEquivalent: "")
                        header.isEnabled = false
                        subMenu.addItem(header)
                        subMenu.addItem(.separator())

                        for target in analysis.targets.prefix(12) {
                            let shortPreview = target.previewText
                                .replacingOccurrences(of: "\n", with: " ")
                                .prefix(36)
                            let targetTitle = lang.localizedTargetTitle(target.title)
                            let copyTarget = NSMenuItem(
                                title: lang.t("复制 \(targetTitle) → \(shortPreview)", "Copy \(targetTitle) → \(shortPreview)"),
                                action: #selector(copyClickedCell(_:)),
                                keyEquivalent: ""
                            )
                            copyTarget.target = self
                            copyTarget.representedObject = target.targetValue.displayText
                            subMenu.addItem(copyTarget)

                            if parent.isEditable {
                                let applyTarget = NSMenuItem(
                                    title: lang.t("应用 \(targetTitle)", "Apply \(targetTitle)"),
                                    action: #selector(applyTransformedCell(_:)),
                                    keyEquivalent: ""
                                )
                                applyTarget.target = self
                                applyTarget.representedObject = (clickedRow, colMeta.name, target.targetValue)
                                subMenu.addItem(applyTarget)
                            }
                        }
                        transformItem.submenu = subMenu
                        menu.addItem(transformItem)
                    }

                    if parent.isEditable {
                        let setNull = NSMenuItem(title: lang.t("设为 NULL", "Set to NULL"), action: #selector(setClickedCellNull(_:)), keyEquivalent: "")
                        setNull.target = self
                        setNull.representedObject = (clickedRow, colMeta.name)
                        menu.addItem(setNull)
                    }
                    menu.addItem(.separator())
                }
            }

            let lang = parent.language
            let targetRows = targetRowIndices(clickedRow: clickedRow)
            let rowCount = targetRows.count

            let copyJSON = NSMenuItem(
                title: rowCount > 1 ? lang.t("复制选中 \(rowCount) 行为 JSON", "Copy \(rowCount) Rows as JSON") : lang.t("复制整行为 JSON", "Copy Row as JSON"),
                action: #selector(copyRowsJSON(_:)),
                keyEquivalent: ""
            )
            copyJSON.target = self
            copyJSON.representedObject = targetRows
            menu.addItem(copyJSON)

            let copyCSV = NSMenuItem(
                title: rowCount > 1 ? lang.t("复制选中 \(rowCount) 行为 CSV", "Copy \(rowCount) Rows as CSV") : lang.t("复制整行为 CSV", "Copy Row as CSV"),
                action: #selector(copyRowsCSV(_:)),
                keyEquivalent: ""
            )
            copyCSV.target = self
            copyCSV.representedObject = targetRows
            menu.addItem(copyCSV)

            let copyTSV = NSMenuItem(
                title: rowCount > 1 ? lang.t("复制选中 \(rowCount) 行为 TSV (制表符)", "Copy \(rowCount) Rows as TSV") : lang.t("复制整行为 TSV (制表符)", "Copy Row as TSV"),
                action: #selector(copyRowsTSV(_:)),
                keyEquivalent: ""
            )
            copyTSV.target = self
            copyTSV.representedObject = targetRows
            menu.addItem(copyTSV)

            let copyInsert = NSMenuItem(
                title: rowCount > 1 ? lang.t("复制选中 \(rowCount) 行为 SQL INSERT", "Copy \(rowCount) Rows as SQL INSERT") : lang.t("复制整行为 SQL INSERT", "Copy Row as SQL INSERT"),
                action: #selector(copyRowsSQLInsert(_:)),
                keyEquivalent: ""
            )
            copyInsert.target = self
            copyInsert.representedObject = targetRows
            menu.addItem(copyInsert)

            let copyMD = NSMenuItem(
                title: rowCount > 1 ? lang.t("复制选中 \(rowCount) 行为 Markdown", "Copy \(rowCount) Rows as Markdown") : lang.t("复制整行为 Markdown", "Copy Row as Markdown"),
                action: #selector(copyRowsMarkdown(_:)),
                keyEquivalent: ""
            )
            copyMD.target = self
            copyMD.representedObject = targetRows
            menu.addItem(copyMD)

            menu.addItem(.separator())
            let fitCols = NSMenuItem(title: lang.t("自动调整列宽", "Auto-Fit Column Widths"), action: #selector(autoFitColumns(_:)), keyEquivalent: "")
            fitCols.target = self
            menu.addItem(fitCols)

            if clickedCol >= 0 && clickedCol < tableView.tableColumns.count {
                let colID = tableView.tableColumns[clickedCol].identifier.rawValue
                if colID != "__row_num__" {
                    if parent.onTogglePinColumn != nil {
                        let isPinned = parent.pinnedColumns.contains(colID)
                        let pinItem = NSMenuItem(
                            title: isPinned ? lang.t("取消固定列 '\(colID)'", "Unpin Column '\(colID)'") : lang.t("固定列到左侧 '\(colID)'", "Pin Column Left '\(colID)'"),
                            action: #selector(togglePinClickedColumn(_:)),
                            keyEquivalent: ""
                        )
                        pinItem.target = self
                        pinItem.representedObject = colID
                        menu.addItem(pinItem)
                    }
                    if parent.onHideColumn != nil {
                        let hideItem = NSMenuItem(
                            title: lang.t("隐藏列 '\(colID)'", "Hide Column '\(colID)'"),
                            action: #selector(hideClickedColumn(_:)),
                            keyEquivalent: ""
                        )
                        hideItem.target = self
                        hideItem.representedObject = colID
                        menu.addItem(hideItem)
                    }
                }
            }

            if parent.isEditable {
                menu.addItem(.separator())
                if parent.onDuplicateRow != nil {
                    let dupItem = NSMenuItem(
                        title: lang.t("复制该行（新建插入）", "Duplicate Row"),
                        action: #selector(duplicateRow(_:)),
                        keyEquivalent: ""
                    )
                    dupItem.target = self
                    dupItem.tag = clickedRow
                    menu.addItem(dupItem)
                }
                let isMarked = parent.pendingChanges?.isRowMarkedForDelete(clickedRow) ?? false
                let deleteItem = NSMenuItem(
                    title: isMarked ? lang.t("取消标记删除", "Unmark Row for Deletion") : lang.t("标记为删除", "Mark Row for Deletion"),
                    action: #selector(toggleDeleteRow(_:)),
                    keyEquivalent: ""
                )
                deleteItem.target = self
                deleteItem.tag = clickedRow
                menu.addItem(deleteItem)
            }
        }

        @objc private func copyClickedCell(_ sender: NSMenuItem) {
            guard let text = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        @objc private func setClickedCellNull(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (Int, String) else { return }
            parent.onEditCell?(info.0, info.1, .null)
        }

        @objc private func applyTransformedCell(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (Int, String, CellValue) else { return }
            parent.onEditCell?(info.0, info.1, info.2)
        }

        private enum RowCopyFormat {
            case json, csv, tsv, sqlInsert, markdown
        }

        private func targetRowIndices(clickedRow: Int? = nil) -> [Int] {
            let maxRow = parent.result.rows.count
            guard let tableView else {
                if let clickedRow, clickedRow >= 0, clickedRow < maxRow { return [clickedRow] }
                return []
            }
            let selected = tableView.selectedRowIndexes
            if let clickedRow, clickedRow >= 0, clickedRow < maxRow {
                if selected.contains(clickedRow) && selected.count > 1 {
                    return Array(selected).sorted().filter { $0 >= 0 && $0 < maxRow }
                }
                return [clickedRow]
            }
            return Array(selected).sorted().filter { $0 >= 0 && $0 < maxRow }
        }

        private func effectiveResult(for rowIndices: [Int]) -> QueryResult {
            let cols = parent.result.columns
            let rows: [[CellValue]] = rowIndices.compactMap { rowIdx in
                guard rowIdx >= 0, rowIdx < parent.result.rows.count else { return nil }
                let orig = parent.result.rows[rowIdx]
                return (0..<cols.count).map { colIdx in
                    let base = colIdx < orig.count ? orig[colIdx] : .null
                    return parent.pendingChanges?.effectiveValue(
                        rowIndex: rowIdx,
                        column: cols[colIdx].name,
                        original: base
                    ) ?? base
                }
            }
            return QueryResult(
                columns: cols,
                rows: rows,
                sourceTable: parent.result.sourceTable,
                primaryKeyColumns: parent.result.primaryKeyColumns
            )
        }

        private func copyRows(_ rowIndices: [Int], format: RowCopyFormat) {
            guard !rowIndices.isEmpty else { return }
            let subset = effectiveResult(for: rowIndices)
            let text: String
            switch format {
            case .json:
                text = ResultExporter.exportJSON(result: subset)
            case .csv:
                text = ResultExporter.exportCSV(result: subset)
            case .tsv:
                text = ResultExporter.exportTSV(result: subset, includeHeaders: false)
            case .sqlInsert:
                text = ResultExporter.exportSQLInsert(
                    result: subset,
                    tableName: parent.result.sourceTable ?? "table_name",
                    dialect: parent.dialect
                )
            case .markdown:
                text = ResultExporter.exportMarkdown(result: subset)
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        @objc private func copyRowsJSON(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? [Int] else { return }
            copyRows(rows, format: .json)
        }

        @objc private func copyRowsCSV(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? [Int] else { return }
            copyRows(rows, format: .csv)
        }

        @objc private func copyRowsTSV(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? [Int] else { return }
            copyRows(rows, format: .tsv)
        }

        @objc private func copyRowsSQLInsert(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? [Int] else { return }
            copyRows(rows, format: .sqlInsert)
        }

        @objc private func copyRowsMarkdown(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? [Int] else { return }
            copyRows(rows, format: .markdown)
        }

        @objc private func autoFitColumns(_ sender: NSMenuItem) {
            guard let tableView else { return }
            for tableCol in tableView.tableColumns where tableCol.identifier.rawValue != "__row_num__" {
                let colName = tableCol.identifier.rawValue
                if let colIdx = columnIndexByName[colName], colIdx < parent.result.columns.count {
                    tableCol.width = estimatedColumnWidth(for: colIdx, column: parent.result.columns[colIdx], result: parent.result)
                }
            }
        }

        func copyHighlightedCellOrRow() -> Bool {
            let selectedRows = targetRowIndices()
            if selectedRows.count > 1 {
                copyRows(selectedRows, format: .tsv)
                return true
            }
            if let cell = highlightedCell,
               cell.row >= 0, cell.row < parent.result.rows.count,
               let colIdx = columnIndexByName[cell.colID],
               colIdx < parent.result.rows[cell.row].count {
                let val = parent.pendingChanges?.effectiveValue(
                    rowIndex: cell.row,
                    column: cell.colID,
                    original: parent.result.rows[cell.row][colIdx]
                ) ?? parent.result.rows[cell.row][colIdx]
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(val.displayText, forType: .string)
                return true
            }
            if let firstRow = selectedRows.first {
                copyRows([firstRow], format: .tsv)
                return true
            }
            return false
        }

        @objc private func filterByClickedValue(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (String, CellValue) else { return }
            parent.onFilterByValue?(info.0, info.1)
        }

        @objc private func quickLookClickedCell(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (Int, String) else { return }
            parent.onQuickLookCell?(info.0, info.1)
        }

        @objc private func peekClickedForeignKey(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (ForeignKeyMetadata, CellValue) else { return }
            parent.onPeekForeignKey?(info.0, info.1)
        }

        @objc private func jumpClickedForeignKey(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (ForeignKeyMetadata, CellValue) else { return }
            parent.onJumpForeignKey?(info.0, info.1)
        }

        @objc private func togglePinClickedColumn(_ sender: NSMenuItem) {
            guard let col = sender.representedObject as? String else { return }
            parent.onTogglePinColumn?(col)
        }

        @objc private func hideClickedColumn(_ sender: NSMenuItem) {
            guard let col = sender.representedObject as? String else { return }
            parent.onHideColumn?(col)
        }

        @objc private func duplicateRow(_ sender: NSMenuItem) {
            parent.onDuplicateRow?(sender.tag)
        }

        @objc private func toggleDeleteRow(_ sender: NSMenuItem) {
            parent.onToggleDeleteRow?(sender.tag)
        }

        private func makeTextCellView(identifier: NSUserInterfaceItemIdentifier, width: CGFloat, editable: Bool) -> NSTableCellView {
            let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: width, height: 24))
            cell.identifier = identifier
            cell.autoresizesSubviews = true

            let tf = NSTextField(frame: NSRect(x: 4, y: 3, width: max(10, width - 8), height: 18))
            tf.wantsLayer = true
            tf.isBordered = false
            tf.drawsBackground = false
            tf.isEditable = editable
            tf.isSelectable = editable
            tf.lineBreakMode = .byTruncatingTail
            tf.cell?.truncatesLastVisibleLine = true
            tf.cell?.usesSingleLineMode = true
            tf.autoresizingMask = [.width]
            cell.addSubview(tf)
            cell.textField = tf
            return cell
        }
    }
}

private final class DataGridTableView: NSTableView {
    var onCellClicked: ((_ row: Int, _ column: Int) -> Void)?
    var onCopyRequested: (() -> Bool)?
    var onPasteRequested: (() -> Bool)?
    var onQuickLookRequested: (() -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let clickedCol = column(at: point)
        super.mouseDown(with: event)
        if clickedRow >= 0 && clickedCol >= 0 {
            onCellClicked?(clickedRow, clickedCol)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Spacebar triggers rich Quick Look on the highlighted cell when not editing text.
        if event.keyCode == 49, editedRow == -1, onQuickLookRequested?() == true {
            return
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        _ = onCopyRequested?()
    }

    @objc func paste(_ sender: Any?) {
        _ = onPasteRequested?()
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let event, !event.modifierFlags.intersection([.shift, .command]).isEmpty {
            return false
        }
        if responder is NSTextField, selectedRowIndexes.count > 1 {
            return false
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return selectedRow >= 0 || !selectedRowIndexes.isEmpty
        }
        if item.action == #selector(paste(_:)) {
            return onPasteRequested != nil
        }
        return super.validateUserInterfaceItem(item)
    }
}
