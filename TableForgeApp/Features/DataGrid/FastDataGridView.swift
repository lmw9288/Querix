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

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = NSTableView()
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsMultipleSelection = false
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.headerView = NSTableHeaderView()

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator

        let menu = NSMenu()
        menu.delegate = context.coordinator
        tableView.menu = menu

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.syncColumnsAndReload(with: self)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncColumnsAndReload(with: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
        var parent: FastDataGridView
        weak var tableView: NSTableView?
        private var currentColumnSignature: [String] = []

        init(parent: FastDataGridView) {
            self.parent = parent
        }

        func syncColumnsAndReload(with newParent: FastDataGridView) {
            guard let tableView else { return }
            let signature = newParent.result.columns.map { "\($0.name)|\($0.isPrimaryKey)" }
            if signature != currentColumnSignature {
                for existing in tableView.tableColumns {
                    tableView.removeTableColumn(existing)
                }

                // Leading row number / status column
                let rowNumCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("__row_num__"))
                rowNumCol.title = "#"
                rowNumCol.width = 44
                rowNumCol.minWidth = 36
                rowNumCol.maxWidth = 72
                tableView.addTableColumn(rowNumCol)

                for col in newParent.result.columns {
                    let tableCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.name))
                    let pkPrefix = col.isPrimaryKey ? "🔑 " : ""
                    let sortSuffix: String
                    if let sort = newParent.sortOrder, sort.column == col.name {
                        sortSuffix = sort.ascending ? " ▲" : " ▼"
                    } else {
                        sortSuffix = ""
                    }
                    tableCol.title = "\(pkPrefix)\(col.name)\(sortSuffix)"
                    tableCol.width = max(110, min(260, CGFloat(col.name.count * 10 + 48)))
                    tableCol.minWidth = 60
                    tableView.addTableColumn(tableCol)
                }
                currentColumnSignature = signature
            } else {
                // Update sort indicators on headers without rebuilding columns
                for tableCol in tableView.tableColumns where tableCol.identifier.rawValue != "__row_num__" {
                    let colName = tableCol.identifier.rawValue
                    let isPK = newParent.result.columns.first(where: { $0.name == colName })?.isPrimaryKey ?? false
                    let pkPrefix = isPK ? "🔑 " : ""
                    let sortSuffix: String
                    if let sort = newParent.sortOrder, sort.column == colName {
                        sortSuffix = sort.ascending ? " ▲" : " ▼"
                    } else {
                        sortSuffix = ""
                    }
                    tableCol.title = "\(pkPrefix)\(colName)\(sortSuffix)"
                }
            }

            tableView.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.result.rows.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < parent.result.rows.count else { return nil }
            let colIdentifier = tableColumn.identifier.rawValue

            if colIdentifier == "__row_num__" {
                let id = NSUserInterfaceItemIdentifier("RowNumCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeTextCellView(identifier: id, editable: false)
                if let tf = cell.textField {
                    tf.stringValue = "\(row + 1)"
                    tf.alignment = .right
                    tf.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                    let markedDelete = parent.pendingChanges?.isRowMarkedForDelete(row) ?? false
                    tf.textColor = markedDelete ? .systemRed : .secondaryLabelColor
                }
                return cell
            }

            guard let colIdx = parent.result.columns.firstIndex(where: { $0.name == colIdentifier }),
                  colIdx < parent.result.rows[row].count else {
                return nil
            }

            let colMeta = parent.result.columns[colIdx]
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
                ?? makeTextCellView(identifier: id, editable: true)

            if let tf = cell.textField {
                tf.tag = (row << 16) | (colIdx & 0xFFFF)
                tf.isEditable = canEditCell
                tf.delegate = self
                tf.alignment = .left
                tf.lineBreakMode = .byTruncatingTail

                if effectiveVal.isNull {
                    tf.stringValue = "NULL"
                    tf.font = NSFontManager.shared.convert(.monospacedSystemFont(ofSize: 12, weight: .regular), toHaveTrait: .italicFontMask)
                    tf.textColor = .tertiaryLabelColor
                } else if case .blob(let data) = effectiveVal {
                    tf.stringValue = "<BLOB \(data.count) B>"
                    tf.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
                    tf.textColor = .systemPurple
                } else {
                    tf.stringValue = effectiveVal.displayText
                    tf.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                    tf.textColor = isDeletedRow ? .systemRed : (isDirty ? .systemOrange : .labelColor)
                }

                tf.toolTip = "\(colMeta.name) (\(colMeta.declaredType.isEmpty ? "ANY" : colMeta.declaredType))"
            }

            cell.wantsLayer = true
            if isDeletedRow {
                cell.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.10).cgColor
            } else if isDirty {
                cell.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
            } else {
                cell.layer?.backgroundColor = NSColor.clear.cgColor
            }

            return cell
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            let colID = tableColumn.identifier.rawValue
            guard colID != "__row_num__" else { return }
            parent.onSortColumn?(colID)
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

            if clickedCol >= 1 && (clickedCol - 1) < parent.result.columns.count {
                let colMeta = parent.result.columns[clickedCol - 1]
                let cellValue = parent.pendingChanges?.effectiveValue(
                    rowIndex: clickedRow,
                    column: colMeta.name,
                    original: parent.result.rows[clickedRow][clickedCol - 1]
                ) ?? parent.result.rows[clickedRow][clickedCol - 1]

                let copyCell = NSMenuItem(title: "Copy Cell Value", action: #selector(copyClickedCell(_:)), keyEquivalent: "")
                copyCell.target = self
                copyCell.representedObject = cellValue.displayText
                menu.addItem(copyCell)

                if parent.isEditable {
                    let setNull = NSMenuItem(title: "Set to NULL", action: #selector(setClickedCellNull(_:)), keyEquivalent: "")
                    setNull.target = self
                    setNull.representedObject = (clickedRow, colMeta.name)
                    menu.addItem(setNull)
                }
                menu.addItem(.separator())
            }

            let copyJSON = NSMenuItem(title: "Copy Row as JSON", action: #selector(copyRowJSON(_:)), keyEquivalent: "")
            copyJSON.target = self
            copyJSON.tag = clickedRow
            menu.addItem(copyJSON)

            let copyCSV = NSMenuItem(title: "Copy Row as CSV", action: #selector(copyRowCSV(_:)), keyEquivalent: "")
            copyCSV.target = self
            copyCSV.tag = clickedRow
            menu.addItem(copyCSV)

            if parent.isEditable {
                menu.addItem(.separator())
                let isMarked = parent.pendingChanges?.isRowMarkedForDelete(clickedRow) ?? false
                let deleteItem = NSMenuItem(
                    title: isMarked ? "Unmark Row for Deletion" : "Mark Row for Deletion",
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

        @objc private func toggleDeleteRow(_ sender: NSMenuItem) {
            parent.onToggleDeleteRow?(sender.tag)
        }

        private func makeTextCellView(identifier: NSUserInterfaceItemIdentifier, editable: Bool) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let tf = NSTextField()
            tf.isBordered = false
            tf.drawsBackground = false
            tf.isEditable = editable
            tf.isSelectable = true
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf

            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
    }
}
