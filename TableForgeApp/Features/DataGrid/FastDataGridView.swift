import SwiftUI
import AppKit
import TableForgeCore

struct FastDataGridView: NSViewRepresentable {
    let result: QueryResult
    let pendingChanges: PendingChangeSet?
    let sortOrder: TableSortOrder?
    let isEditable: Bool
    let onSortColumn: ((String) -> Void)?
    let onEditCell: ((_ rowIndex: Int, _ columnName: String, _ newValue: CellValue) -> Void)?
    let onToggleDeleteRow: ((_ rowIndex: Int) -> Void)?
    var onSelectRow: ((Int?) -> Void)? = nil
    var onSelectCell: ((_ rowIndex: Int, _ columnName: String) -> Void)? = nil
    var onDuplicateRow: ((_ rowIndex: Int) -> Void)? = nil
    var onFilterByValue: ((_ columnName: String, _ value: CellValue) -> Void)? = nil
    var dialect: (any SQLDialect)? = nil
    var language: AppLanguage = .zhHans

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
        tableView.allowsMultipleSelection = false
        tableView.rowHeight = 24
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
        private var lastSortOrder: TableSortOrder?
        private var lastIsEditable: Bool?
        private var currentColumnSignature: [String] = []
        private var columnIndexByName: [String: Int] = [:]
        private var highlightedCell: (row: Int, colID: String)?

        init(parent: FastDataGridView) {
            self.parent = parent
        }

        func syncIfNeeded(with newParent: FastDataGridView) {
            self.parent = newParent
            guard let tableView else { return }

            let resultChanged = lastResultID != newParent.result.id
            let changesChanged = lastPendingChanges != newParent.pendingChanges
            let sortChanged = lastSortOrder != newParent.sortOrder
            let editableChanged = lastIsEditable != newParent.isEditable

            guard resultChanged || changesChanged || sortChanged || editableChanged else {
                return
            }

            if resultChanged {
                var idxMap: [String: Int] = [:]
                idxMap.reserveCapacity(newParent.result.columns.count)
                for (index, col) in newParent.result.columns.enumerated() {
                    idxMap[col.name] = index
                }
                columnIndexByName = idxMap

                let signature = newParent.result.columns.map { "\($0.name)|\($0.isPrimaryKey)" }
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

                    for (colIndex, col) in newParent.result.columns.enumerated() {
                        let tableCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.name))
                        tableCol.title = headerTitle(for: col, sortOrder: newParent.sortOrder)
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
                if changesChanged || editableChanged {
                    // Only reload currently visible rows/columns to preserve scroll offset and avoid full reload lag.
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
            lastSortOrder = newParent.sortOrder
            lastIsEditable = newParent.isEditable
        }

        private func estimatedColumnWidth(for colIndex: Int, column: ColumnMetadata, result: QueryResult) -> CGFloat {
            var maxChars = column.name.count + (column.isPrimaryKey ? 3 : 0) + 2
            let sampleCount = min(result.rows.count, 50)
            for rowIdx in 0..<sampleCount where colIndex < result.rows[rowIdx].count {
                let len = min(40, result.rows[rowIdx][colIndex].displayText.count)
                if len > maxChars { maxChars = len }
            }
            return max(72, min(320, CGFloat(maxChars) * 8.2 + 24))
        }

        private func updateHeaderTitles(in tableView: NSTableView, with newParent: FastDataGridView) {
            for tableCol in tableView.tableColumns where tableCol.identifier.rawValue != "__row_num__" {
                let colName = tableCol.identifier.rawValue
                if let colIdx = columnIndexByName[colName], colIdx < newParent.result.columns.count {
                    tableCol.title = headerTitle(for: newParent.result.columns[colIdx], sortOrder: newParent.sortOrder)
                }
            }
        }

        private func headerTitle(for col: ColumnMetadata, sortOrder: TableSortOrder?) -> String {
            let pkPrefix = col.isPrimaryKey ? "🔑 " : ""
            let sortSuffix: String
            if let sortOrder, sortOrder.column == col.name {
                sortSuffix = sortOrder.ascending ? " ▲" : " ▼"
            } else {
                sortSuffix = ""
            }
            return "\(pkPrefix)\(col.name)\(sortSuffix)"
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
                    tf.font = Self.italicNullFont
                    tf.textColor = .tertiaryLabelColor
                } else if case .blob(let data) = effectiveVal {
                    tf.stringValue = "<BLOB \(data.count) B>"
                    tf.font = Self.blobCellFont
                    tf.textColor = .systemPurple
                } else {
                    tf.stringValue = previewText(for: effectiveVal)
                    tf.font = Self.regularCellFont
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
            parent.onSortColumn?(colID)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let tableView else { return }
            let row = tableView.selectedRow
            parent.onSelectRow?(row >= 0 ? row : nil)
        }

        func handleCellClick(row: Int, tableColumnIndex: Int) {
            guard let tableView,
                  row >= 0, row < parent.result.rows.count,
                  tableColumnIndex >= 0, tableColumnIndex < tableView.tableColumns.count else { return }
            let colID = tableView.tableColumns[tableColumnIndex].identifier.rawValue
            guard colID != "__row_num__", columnIndexByName[colID] != nil else { return }
            updateHighlightedCell(row: row, colID: colID, in: tableView)
            parent.onSelectCell?(row, colID)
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
                    let copyCell = NSMenuItem(title: lang.t("复制单元格值", "Copy Cell Value"), action: #selector(copyClickedCell(_:)), keyEquivalent: "")
                    copyCell.target = self
                    copyCell.representedObject = cellValue.displayText
                    menu.addItem(copyCell)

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
            let copyJSON = NSMenuItem(title: lang.t("复制整行为 JSON", "Copy Row as JSON"), action: #selector(copyRowJSON(_:)), keyEquivalent: "")
            copyJSON.target = self
            copyJSON.tag = clickedRow
            menu.addItem(copyJSON)

            let copyCSV = NSMenuItem(title: lang.t("复制整行为 CSV", "Copy Row as CSV"), action: #selector(copyRowCSV(_:)), keyEquivalent: "")
            copyCSV.target = self
            copyCSV.tag = clickedRow
            menu.addItem(copyCSV)

            let copyInsert = NSMenuItem(title: lang.t("复制整行为 SQL INSERT", "Copy Row as SQL INSERT"), action: #selector(copyRowSQLInsert(_:)), keyEquivalent: "")
            copyInsert.target = self
            copyInsert.tag = clickedRow
            menu.addItem(copyInsert)

            let copyMD = NSMenuItem(title: lang.t("复制整行为 Markdown", "Copy Row as Markdown"), action: #selector(copyRowMarkdown(_:)), keyEquivalent: "")
            copyMD.target = self
            copyMD.tag = clickedRow
            menu.addItem(copyMD)

            menu.addItem(.separator())
            let fitCols = NSMenuItem(title: lang.t("自动调整列宽", "Auto-Fit Column Widths"), action: #selector(autoFitColumns(_:)), keyEquivalent: "")
            fitCols.target = self
            menu.addItem(fitCols)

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

        @objc private func copyRowJSON(_ sender: NSMenuItem) {
            let row = sender.tag
            guard row >= 0, row < parent.result.rows.count else { return }
            let single = QueryResult(columns: parent.result.columns, rows: [parent.result.rows[row]])
            let json = ResultExporter.exportJSON(result: single)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(json, forType: .string)
        }

        @objc private func copyRowCSV(_ sender: NSMenuItem) {
            let row = sender.tag
            guard row >= 0, row < parent.result.rows.count else { return }
            let single = QueryResult(columns: parent.result.columns, rows: [parent.result.rows[row]])
            let csv = ResultExporter.exportCSV(result: single)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(csv, forType: .string)
        }

        @objc private func copyRowSQLInsert(_ sender: NSMenuItem) {
            let row = sender.tag
            guard row >= 0, row < parent.result.rows.count else { return }
            let single = QueryResult(
                columns: parent.result.columns,
                rows: [parent.result.rows[row]],
                sourceTable: parent.result.sourceTable
            )
            let sql = ResultExporter.exportSQLInsert(
                result: single,
                tableName: parent.result.sourceTable ?? "table_name",
                dialect: parent.dialect
            )
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(sql, forType: .string)
        }

        @objc private func copyRowMarkdown(_ sender: NSMenuItem) {
            let row = sender.tag
            guard row >= 0, row < parent.result.rows.count else { return }
            let single = QueryResult(columns: parent.result.columns, rows: [parent.result.rows[row]])
            let md = ResultExporter.exportMarkdown(result: single)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(md, forType: .string)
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
            if let tableView, tableView.selectedRow >= 0, tableView.selectedRow < parent.result.rows.count {
                let single = QueryResult(columns: parent.result.columns, rows: [parent.result.rows[tableView.selectedRow]])
                let csv = ResultExporter.exportCSV(result: single)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(csv, forType: .string)
                return true
            }
            return false
        }

        @objc private func filterByClickedValue(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (String, CellValue) else { return }
            parent.onFilterByValue?(info.0, info.1)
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
            tf.isSelectable = true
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

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let clickedCol = column(at: point)
        super.mouseDown(with: event)
        if clickedRow >= 0 && clickedCol >= 0 {
            onCellClicked?(clickedRow, clickedCol)
        }
    }

    @objc func copy(_ sender: Any?) {
        _ = onCopyRequested?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return selectedRow >= 0
        }
        return super.validateUserInterfaceItem(item)
    }
}
