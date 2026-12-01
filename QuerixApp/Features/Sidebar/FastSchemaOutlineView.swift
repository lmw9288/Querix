import SwiftUI
import AppKit
import QuerixCore

struct FastSchemaOutlineView: NSViewRepresentable {
    let appState: AppState
    let language: AppLanguage
    let connectionID: UUID?
    let schemaRevision: Int
    let activeDatabases: [String]
    let selectedSidebarDatabase: String?
    let searchText: String
    let activeTabKey: String?
    let expandToggleToken: Int
    let shouldExpandAllOnToggle: Bool

    let onOpenData: (_ database: String, _ tableName: String) -> Void
    let onOpenStructure: (_ database: String, _ tableName: String) -> Void
    let onOpenSelectQuery: (_ database: String, _ tableName: String) -> Void
    let onOpenMetadataList: (_ database: String) -> Void
    let onOpenERDiagram: (_ database: String) -> Void
    let onOpenNewSQL: (_ database: String) -> Void
    let onHideDatabase: (_ database: String) -> Void
    let onCopyText: (_ text: String, _ statusMessage: String) -> Void
    let onLoadColumns: (_ database: String, _ tableName: String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let outlineView = SchemaOutlineView()
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        outlineView.headerView = nil
        outlineView.rowHeight = 23
        outlineView.intercellSpacing = NSSize(width: 4, height: 1)
        outlineView.indentationPerLevel = 13
        outlineView.autoresizesOutlineColumn = true
        outlineView.usesAutomaticRowHeights = false
        outlineView.focusRingType = .none
        outlineView.allowsMultipleSelection = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("OutlineColumn"))
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col

        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        outlineView.onPointerSelectRow = { [weak coordinator = context.coordinator] row in
            coordinator?.handlePointerActivation(row: row)
        }
        outlineView.onReturnKey = { [weak coordinator = context.coordinator] openStructure in
            coordinator?.handleReturnKey(openStructure: openStructure)
        }

        let menu = NSMenu()
        menu.delegate = context.coordinator
        outlineView.menu = menu

        scrollView.documentView = outlineView
        context.coordinator.outlineView = outlineView
        context.coordinator.syncIfNeeded(with: self)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.syncIfNeeded(with: self)
    }

    // MARK: - Node Model

    @MainActor
    final class SidebarTreeNode: NSObject {
        enum Kind {
            case database(name: String, tableCount: Int)
            case object(database: String, summary: DatabaseObjectSummary, rowEstimate: Int64?, matchedColHint: String?)
            case columnGroup(database: String, table: String, count: Int?)
            case indexGroup(database: String, table: String, count: Int?)
            case column(database: String, table: String, meta: ColumnMetadata, isMatched: Bool)
            case index(database: String, table: String, meta: IndexMetadata, isMatched: Bool)
            case placeholder(text: String)
        }

        let nodeID: String
        var kind: Kind
        var children: [SidebarTreeNode] = []

        init(nodeID: String, kind: Kind) {
            self.nodeID = nodeID
            self.kind = kind
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        var parent: FastSchemaOutlineView
        weak var outlineView: SchemaOutlineView?

        private var rootNodes: [SidebarTreeNode] = []
        private var nodesByID: [String: SidebarTreeNode] = [:]
        private var objectNodeByDBTable: [String: SidebarTreeNode] = [:]
        private var autoExpandedDBs: Set<String> = []

        private var lastConnectionID: UUID?
        private var lastSchemaRevision: Int = -1
        private var lastDatabases: [String] = []
        private var lastSelectedSidebarDatabase: String?
        private var lastSearchText: String = "\u{0000}"
        private var lastActiveTabKey: String?
        private var lastExpandToggleToken: Int = 0
        private var suppressSelectionSync = false
        private var suppressExpansionSelection = false

        init(parent: FastSchemaOutlineView) {
            self.parent = parent
        }

        func syncIfNeeded(with newParent: FastSchemaOutlineView) {
            self.parent = newParent
            guard let outlineView else { return }

            let connectionChanged = lastConnectionID != newParent.connectionID
            if connectionChanged {
                lastConnectionID = newParent.connectionID
                autoExpandedDBs.removeAll()
                nodesByID.removeAll()
                objectNodeByDBTable.removeAll()
                rootNodes.removeAll()
            }

            let dataChanged = connectionChanged
                || lastSchemaRevision != newParent.schemaRevision
                || lastDatabases != newParent.activeDatabases
                || lastSearchText != newParent.searchText

            if dataChanged {
                rebuildTree(with: newParent)
                outlineView.reloadData()

                // Keep multi-DB connections collapsed by default; expand matching DBs during search
                // or auto-expand once when only a single database is mounted.
                let isSearching = !newParent.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                suppressExpansionSelection = true
                for node in rootNodes {
                    if case .database(let dbName, _) = node.kind {
                        if isSearching {
                            if !node.children.isEmpty {
                                outlineView.expandItem(node)
                            }
                        } else if rootNodes.count == 1, !autoExpandedDBs.contains(dbName) {
                            autoExpandedDBs.insert(dbName)
                            outlineView.expandItem(node)
                        }
                    }
                }
                for objectNode in objectNodeByDBTable.values where outlineView.isItemExpanded(objectNode) {
                    loadStructureIfNeeded(for: objectNode)
                }
                suppressExpansionSelection = false

                lastSchemaRevision = newParent.schemaRevision
                lastDatabases = newParent.activeDatabases
                lastSearchText = newParent.searchText
            }

            if lastExpandToggleToken != newParent.expandToggleToken {
                lastExpandToggleToken = newParent.expandToggleToken
                suppressExpansionSelection = true
                for node in rootNodes {
                    if newParent.shouldExpandAllOnToggle {
                        outlineView.expandItem(node)
                    } else {
                        outlineView.collapseItem(node)
                    }
                }
                suppressExpansionSelection = false
            }

            if lastActiveTabKey != newParent.activeTabKey
                || lastSelectedSidebarDatabase != newParent.selectedSidebarDatabase
                || dataChanged {
                lastActiveTabKey = newParent.activeTabKey
                lastSelectedSidebarDatabase = newParent.selectedSidebarDatabase
                syncSelection(
                    activeTabKey: newParent.activeTabKey,
                    selectedDatabase: newParent.selectedSidebarDatabase ?? newParent.activeDatabases.first,
                    in: outlineView
                )
            }
        }

        private func node(id: String, kind: SidebarTreeNode.Kind) -> SidebarTreeNode {
            if let existing = nodesByID[id] {
                existing.kind = kind
                return existing
            }
            let created = SidebarTreeNode(nodeID: id, kind: kind)
            nodesByID[id] = created
            return created
        }

        private func rebuildTree(with p: FastSchemaOutlineView) {
            let state = p.appState
            let dbs: [String] = {
                if !p.activeDatabases.isEmpty { return p.activeDatabases }
                if state.activeProfile?.kind.isFileBased == true { return ["main"] }
                return []
            }()

            let q = p.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var nextRoots: [SidebarTreeNode] = []
            var seenIDs = Set<String>()
            var nextObjectLookup: [String: SidebarTreeNode] = [:]

            for db in dbs {
                let rawObjects = state.objectsByDatabase[db] ?? (dbs.count <= 1 ? state.objects : [])
                let metaList = state.tableMetadataByDatabase[db] ?? []
                var rowEstimates: [String: Int64] = [:]
                rowEstimates.reserveCapacity(metaList.count)
                for m in metaList {
                    if let r = m.rowCountEstimate {
                        rowEstimates[m.name] = r
                    }
                }

                var tableCount = 0
                var childNodes: [SidebarTreeNode] = []
                var columnCounts: [String: Int] = [:]
                for metadata in metaList {
                    if let count = metadata.columnCount {
                        columnCounts[metadata.name] = count
                    }
                }

                for obj in rawObjects {
                    if obj.kind == .table { tableCount += 1 }
                    if obj.kind == .index { continue }

                    let cachedCols = state.cachedColumns(database: db, table: obj.name)
                    let cachedIndexes = state.cachedIndexes(database: db, table: obj.name)
                    var matchedColHint: String?
                    if !q.isEmpty {
                        let nameMatches = obj.name.lowercased().contains(q)
                        if !nameMatches {
                            let matchedColumns = (cachedCols ?? []).filter { $0.name.lowercased().contains(q) }.map(\.name)
                            let matchedIndexes = (cachedIndexes ?? []).filter { $0.name.lowercased().contains(q) }.map(\.name)
                            let matched = matchedColumns + matchedIndexes
                            guard !matched.isEmpty else {
                                continue
                            }
                            matchedColHint = matched.prefix(2).joined(separator: ", ")
                        }
                    }

                    let objID = "obj:\(db):\(obj.kind.rawValue):\(obj.name)"
                    seenIDs.insert(objID)
                    let objNode = node(
                        id: objID,
                        kind: .object(
                            database: db,
                            summary: obj,
                            rowEstimate: obj.kind == .table ? rowEstimates[obj.name] : nil,
                            matchedColHint: matchedColHint
                        )
                    )
                    if obj.kind == .table || obj.kind == .view {
                        nextObjectLookup["\(db):\(obj.name)"] = objNode
                    }

                    if obj.kind == .table || obj.kind == .view {
                        var groups: [SidebarTreeNode] = []
                        let columnGroupID = "columns:\(db):\(obj.name)"
                        seenIDs.insert(columnGroupID)
                        let columnGroup = node(
                            id: columnGroupID,
                            kind: .columnGroup(
                                database: db,
                                table: obj.name,
                                count: cachedCols?.count ?? columnCounts[obj.name]
                            )
                        )
                        if let cols = cachedCols {
                            columnGroup.children = cols.map { col in
                                let colID = "col:\(db):\(obj.name):\(col.name)"
                                seenIDs.insert(colID)
                                let isColMatch = !q.isEmpty && col.name.lowercased().contains(q)
                                return node(
                                    id: colID,
                                    kind: .column(database: db, table: obj.name, meta: col, isMatched: isColMatch)
                                )
                            }
                        } else {
                            let placeholderID = "ph:columns:\(db):\(obj.name)"
                            seenIDs.insert(placeholderID)
                            columnGroup.children = [node(
                                id: placeholderID,
                                kind: .placeholder(text: p.language.t("加载字段中...", "Loading columns..."))
                            )]
                        }
                        groups.append(columnGroup)

                        if obj.kind == .table {
                            let indexGroupID = "indexes:\(db):\(obj.name)"
                            seenIDs.insert(indexGroupID)
                            let indexGroup = node(
                                id: indexGroupID,
                                kind: .indexGroup(database: db, table: obj.name, count: cachedIndexes?.count)
                            )
                            if let indexes = cachedIndexes {
                                indexGroup.children = indexes.map { index in
                                    let indexID = "index:\(db):\(obj.name):\(index.name)"
                                    seenIDs.insert(indexID)
                                    let isIndexMatch = !q.isEmpty && index.name.lowercased().contains(q)
                                    return node(
                                        id: indexID,
                                        kind: .index(database: db, table: obj.name, meta: index, isMatched: isIndexMatch)
                                    )
                                }
                            } else {
                                let placeholderID = "ph:indexes:\(db):\(obj.name)"
                                seenIDs.insert(placeholderID)
                                indexGroup.children = [node(
                                    id: placeholderID,
                                    kind: .placeholder(text: p.language.t("加载索引中...", "Loading indexes..."))
                                )]
                            }
                            groups.append(indexGroup)
                        }

                        objNode.children = groups
                    } else {
                        objNode.children = []
                    }

                    childNodes.append(objNode)
                }

                if state.activeProfile?.kind == .redis {
                    if let keyCount = state.redisKeyCountsByDatabase[db], let displayCount = Int(exactly: keyCount) {
                        tableCount = displayCount
                    } else {
                        tableCount = -1
                    }
                }

                let dbID = "db:\(db)"
                seenIDs.insert(dbID)
                let dbNode = node(id: dbID, kind: .database(name: db, tableCount: tableCount))
                dbNode.children = childNodes
                nextRoots.append(dbNode)
            }

            // Prune stale node references when databases/tables are removed.
            if nodesByID.count > seenIDs.count + 64 {
                nodesByID = nodesByID.filter { seenIDs.contains($0.key) }
            }
            objectNodeByDBTable = nextObjectLookup
            rootNodes = nextRoots
        }

        private func databaseName(for node: SidebarTreeNode) -> String? {
            switch node.kind {
            case .database(let name, _): return name
            case .object(let db, _, _, _): return db
            case .columnGroup(let db, _, _), .indexGroup(let db, _, _): return db
            case .column(let db, _, _, _), .index(let db, _, _, _): return db
            case .placeholder: return nil
            }
        }

        private func syncSelection(
            activeTabKey: String?,
            selectedDatabase: String?,
            in outlineView: NSOutlineView
        ) {
            if let activeTabKey,
               let targetNode = objectNodeByDBTable[activeTabKey] ?? nodesByID[activeTabKey] {
                let row = outlineView.row(forItem: targetNode)
                if row >= 0 {
                    if outlineView.selectedRow != row {
                        suppressSelectionSync = true
                        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                        suppressSelectionSync = false
                    }
                    return
                }
            }

            guard let selectedDatabase,
                  let dbNode = nodesByID["db:\(selectedDatabase)"] else { return }

            let currentSelectedDB: String? = {
                let r = outlineView.selectedRow
                guard r >= 0, let item = outlineView.item(atRow: r) as? SidebarTreeNode else { return nil }
                return databaseName(for: item)
            }()
            guard currentSelectedDB != selectedDatabase else { return }

            let row = outlineView.row(forItem: dbNode)
            guard row >= 0 else { return }
            suppressSelectionSync = true
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            suppressSelectionSync = false
        }

        // MARK: - NSOutlineViewDataSource

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? SidebarTreeNode else {
                return rootNodes.count
            }
            return node.children.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? SidebarTreeNode else {
                return rootNodes[index]
            }
            return node.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? SidebarTreeNode else { return false }
            switch node.kind {
            case .database:
                return true
            case .object(_, let summary, _, _):
                return summary.kind == .table || summary.kind == .view
            case .columnGroup(_, _, let count), .indexGroup(_, _, let count):
                return count.map { $0 > 0 } ?? true
            case .column, .index, .placeholder:
                return false
            }
        }

        // MARK: - NSOutlineViewDelegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? SidebarTreeNode else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarCellView)
                ?? SidebarCellView(identifier: identifier)

            switch node.kind {
            case .database(let name, let tableCount):
                cell.configure(
                    symbolName: "cylinder.fill",
                    symbolTint: .controlAccentColor,
                    title: name,
                    titleFont: .systemFont(ofSize: 12.5, weight: .semibold),
                    titleColor: .labelColor,
                    trailingText: tableCount < 0 ? "–" : "\(tableCount)",
                    trailingFont: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
                )

            case .object(_, let summary, let rowEstimate, let matchedColHint):
                let iconName: String
                let iconTint: NSColor
                switch summary.kind {
                case .table:
                    iconName = "tablecells"
                    iconTint = .secondaryLabelColor
                case .view:
                    iconName = "eye"
                    iconTint = .systemOrange
                case .index:
                    iconName = "bolt.horizontal"
                    iconTint = .systemPurple
                case .trigger:
                    iconName = "bolt.ring.closed"
                    iconTint = .systemYellow
                case .function, .procedure:
                    iconName = "function"
                    iconTint = .systemTeal
                case .sequence:
                    iconName = "number"
                    iconTint = .systemIndigo
                case .enumType:
                    iconName = "list.bullet.indent"
                    iconTint = .systemPink
                case .key:
                    iconName = "key.fill"
                    iconTint = .systemOrange
                }
                let displayTitle = matchedColHint.map { "\(summary.name) (\($0))" } ?? summary.name
                let trailing = rowEstimate.map(Self.compactCount)
                cell.configure(
                    symbolName: iconName,
                    symbolTint: iconTint,
                    title: displayTitle,
                    titleFont: .systemFont(ofSize: 12.5, weight: .regular),
                    titleColor: .labelColor,
                    trailingText: trailing,
                    trailingFont: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
                )

            case .columnGroup(_, _, let count):
                let countText = count.map(String.init) ?? "…"
                cell.configure(
                    symbolName: "list.bullet",
                    symbolTint: .secondaryLabelColor,
                    title: parent.language.t("字段（\(countText)）", "Fields (\(countText))"),
                    titleFont: .systemFont(ofSize: 11.5, weight: .medium),
                    titleColor: .secondaryLabelColor,
                    trailingText: nil,
                    trailingFont: .systemFont(ofSize: 10)
                )

            case .indexGroup(_, _, let count):
                let countText = count.map(String.init) ?? "…"
                cell.configure(
                    symbolName: "bolt.horizontal",
                    symbolTint: .systemPurple,
                    title: parent.language.t("索引（\(countText)）", "Indexes (\(countText))"),
                    titleFont: .systemFont(ofSize: 11.5, weight: .medium),
                    titleColor: .secondaryLabelColor,
                    trailingText: nil,
                    trailingFont: .systemFont(ofSize: 10)
                )

            case .column(_, _, let meta, let isMatched):
                cell.configure(
                    symbolName: meta.isPrimaryKey ? "key.fill" : "smallcircle.filled.circle",
                    symbolTint: meta.isPrimaryKey ? .systemOrange : .tertiaryLabelColor,
                    title: meta.name,
                    titleFont: .monospacedSystemFont(ofSize: 11.5, weight: isMatched ? .semibold : .regular),
                    titleColor: isMatched ? .controlAccentColor : .secondaryLabelColor,
                    trailingText: meta.declaredType.isEmpty ? "ANY" : meta.declaredType,
                    trailingFont: .monospacedSystemFont(ofSize: 10, weight: .regular)
                )

            case .index(_, _, let meta, let isMatched):
                let uniqueness = meta.isUnique ? parent.language.t("唯一", "UNIQUE") : nil
                let details = [meta.columns.joined(separator: ", "), uniqueness]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                cell.configure(
                    symbolName: "bolt.horizontal",
                    symbolTint: .systemPurple,
                    title: meta.name,
                    titleFont: .monospacedSystemFont(ofSize: 11.5, weight: isMatched ? .semibold : .regular),
                    titleColor: isMatched ? .controlAccentColor : .secondaryLabelColor,
                    trailingText: details.isEmpty ? nil : details,
                    trailingFont: .monospacedSystemFont(ofSize: 10, weight: .regular)
                )

            case .placeholder(let text):
                cell.configure(
                    symbolName: "hourglass",
                    symbolTint: .tertiaryLabelColor,
                    title: text,
                    titleFont: .systemFont(ofSize: 11, weight: .regular),
                    titleColor: .tertiaryLabelColor,
                    trailingText: nil,
                    trailingFont: .systemFont(ofSize: 10)
                )
            }

            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !suppressSelectionSync, let outlineView else { return }
            let row = outlineView.selectedRow
            guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarTreeNode else { return }
            if let db = databaseName(for: node), parent.appState.selectedSidebarDatabase != db {
                parent.appState.selectedSidebarDatabase = db
            }
        }

        func outlineViewItemWillExpand(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? SidebarTreeNode else { return }
            if !suppressExpansionSelection, let db = databaseName(for: node) {
                if parent.appState.selectedSidebarDatabase != db {
                    parent.appState.selectedSidebarDatabase = db
                }
                if case .database = node.kind, let outlineView {
                    let currentDB: String? = {
                        let r = outlineView.selectedRow
                        guard r >= 0, let selected = outlineView.item(atRow: r) as? SidebarTreeNode else { return nil }
                        return databaseName(for: selected)
                    }()
                    if currentDB != db {
                        let row = outlineView.row(forItem: node)
                        if row >= 0 {
                            suppressSelectionSync = true
                            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                            suppressSelectionSync = false
                        }
                    }
                }
            }
            loadStructureIfNeeded(for: node)
        }

        private func loadStructureIfNeeded(for node: SidebarTreeNode) {
            guard case .object(let db, let summary, _, _) = node.kind,
                  summary.kind == .table || summary.kind == .view else { return }
            let needsColumns = parent.appState.cachedColumns(database: db, table: summary.name) == nil
            let needsIndexes = summary.kind == .table
                && parent.appState.cachedIndexes(database: db, table: summary.name) == nil
            if needsColumns || needsIndexes {
                parent.onLoadColumns(db, summary.name)
            }
        }

        // MARK: - Pointer & Keyboard Activation

        func handlePointerActivation(row: Int) {
            guard !suppressSelectionSync,
                  let outlineView,
                  row >= 0,
                  let node = outlineView.item(atRow: row) as? SidebarTreeNode else { return }

            switch node.kind {
            case .object(let db, let summary, _, _):
                if summary.kind == .table || summary.kind == .view || summary.kind == .key {
                    parent.onOpenData(db, summary.name)
                } else {
                    parent.appState.objectDefinitionTarget = ObjectDefinitionTarget(database: db, object: summary)
                }
            case .column(_, _, let meta, _):
                parent.onCopyText(meta.name, "Copied column '\(meta.name)'")
            case .index(_, _, let meta, _):
                parent.onCopyText(meta.name, "Copied index '\(meta.name)'")
            case .columnGroup(let db, let table, _):
                parent.appState.openTableStructure(table, database: db, section: .columns)
            case .indexGroup(let db, let table, _):
                parent.appState.openTableStructure(table, database: db, section: .indexes)
            case .database(let db, _):
                parent.onOpenMetadataList(db)
            case .placeholder:
                break
            }
        }

        func handleReturnKey(openStructure: Bool) {
            guard let outlineView else { return }
            let row = outlineView.selectedRow
            guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarTreeNode else { return }

            switch node.kind {
            case .database:
                if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                } else {
                    outlineView.expandItem(node)
                }
            case .object(let db, let summary, _, _):
                guard summary.kind == .table || summary.kind == .view else { return }
                if openStructure {
                    parent.onOpenStructure(db, summary.name)
                } else {
                    parent.onOpenData(db, summary.name)
                }
            case .column(_, _, let meta, _):
                parent.onCopyText(meta.name, "Copied column '\(meta.name)'")
            case .columnGroup, .indexGroup:
                if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                } else {
                    outlineView.expandItem(node)
                }
            case .index(_, _, let meta, _):
                parent.onCopyText(meta.name, "Copied index '\(meta.name)'")
            case .placeholder:
                break
            }
        }

        // MARK: - Context Menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outlineView else { return }
            let clickedRow = outlineView.clickedRow
            guard clickedRow >= 0, let node = outlineView.item(atRow: clickedRow) as? SidebarTreeNode else {
                return
            }
            outlineView.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
            let lang = parent.language

            switch node.kind {
            case .database(let dbName, _):
                addMenuItem(menu, title: lang.t("表元数据列表", "Table Metadata List"), action: #selector(ctxMetadataList(_:)), object: dbName)
                addMenuItem(menu, title: lang.t("新建 SQL 查询页", "New SQL Tab"), action: #selector(ctxNewSQL(_:)), object: dbName)
                addMenuItem(menu, title: lang.t("打开 ER 关系图", "ER Diagram"), action: #selector(ctxERDiagram(_:)), object: dbName)
                if parent.appState.activeProfile?.kind.isFileBased == false && parent.activeDatabases.count > 1 {
                    menu.addItem(.separator())
                    addMenuItem(menu, title: lang.t("从侧边栏隐藏 '\(dbName)'", "Hide '\(dbName)' from Sidebar"), action: #selector(ctxHideDB(_:)), object: dbName)
                }

            case .object(let db, let summary, _, _):
                if summary.kind == .table || summary.kind == .view || summary.kind == .key {
                    addMenuItem(menu, title: lang.t("打开数据", "Open Data"), action: #selector(ctxOpenData(_:)), object: (db, summary.name))
                    addMenuItem(menu, title: lang.t("查看结构与 DDL", "View Structure & DDL"), action: #selector(ctxOpenStructure(_:)), object: (db, summary.name))
                    if summary.kind != .key {
                        addMenuItem(menu, title: lang.t("新建 SELECT 查询", "New SELECT Query"), action: #selector(ctxNewSelect(_:)), object: (db, summary.name))
                    }
                    if summary.kind == .table && !parent.appState.isReadOnlyEffective && parent.appState.activeProfile?.kind != .redis {
                        addMenuItem(menu, title: lang.t("生成 Mock 测试数据...", "Generate Mock Rows..."), action: #selector(ctxOpenMockData(_:)), object: (db, summary.name))
                    }
                    menu.addItem(.separator())
                } else {
                    addMenuItem(menu, title: lang.t("查看定义源码...", "Inspect Definition..."), action: #selector(ctxOpenDefinition(_:)), object: (db, summary))
                    menu.addItem(.separator())
                }
                addMenuItem(menu, title: lang.t("复制名称", "Copy Name"), action: #selector(ctxCopyName(_:)), object: summary.name)
                let qualified = parent.appState.connection(for: db)?.dialect.qualifiedTableName(table: summary.name, schema: db) ?? "\(db).\(summary.name)"
                addMenuItem(menu, title: lang.t("复制完整限定名", "Copy Qualified Name"), action: #selector(ctxCopyName(_:)), object: qualified)

            case .column(let db, let table, let meta, _):
                addMenuItem(menu, title: lang.t("复制列名", "Copy Column Name"), action: #selector(ctxCopyName(_:)), object: meta.name)
                addMenuItem(menu, title: lang.t("查询该列去重值 (DISTINCT)", "Query DISTINCT Values"), action: #selector(ctxSelectDistinct(_:)), object: (db, table, meta.name))

            case .index(_, _, let meta, _):
                addMenuItem(menu, title: lang.t("复制索引名", "Copy Index Name"), action: #selector(ctxCopyName(_:)), object: meta.name)

            case .columnGroup, .indexGroup:
                break

            case .placeholder:
                break
            }
        }

        private func addMenuItem(_ menu: NSMenu, title: String, action: Selector, object: Any) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            menu.addItem(item)
        }

        @objc private func ctxMetadataList(_ sender: NSMenuItem) {
            if let db = sender.representedObject as? String { parent.onOpenMetadataList(db) }
        }

        @objc private func ctxNewSQL(_ sender: NSMenuItem) {
            if let db = sender.representedObject as? String { parent.onOpenNewSQL(db) }
        }

        @objc private func ctxERDiagram(_ sender: NSMenuItem) {
            if let db = sender.representedObject as? String { parent.onOpenERDiagram(db) }
        }

        @objc private func ctxHideDB(_ sender: NSMenuItem) {
            if let db = sender.representedObject as? String { parent.onHideDatabase(db) }
        }

        @objc private func ctxOpenData(_ sender: NSMenuItem) {
            if let info = sender.representedObject as? (String, String) { parent.onOpenData(info.0, info.1) }
        }

        @objc private func ctxOpenStructure(_ sender: NSMenuItem) {
            if let info = sender.representedObject as? (String, String) { parent.onOpenStructure(info.0, info.1) }
        }

        @objc private func ctxNewSelect(_ sender: NSMenuItem) {
            if let info = sender.representedObject as? (String, String) { parent.onOpenSelectQuery(info.0, info.1) }
        }

        @objc private func ctxOpenMockData(_ sender: NSMenuItem) {
            if let info = sender.representedObject as? (String, String) {
                parent.appState.mockDataTarget = MockDataTarget(database: info.0, tableName: info.1)
            }
        }

        @objc private func ctxOpenDefinition(_ sender: NSMenuItem) {
            if let info = sender.representedObject as? (String, DatabaseObjectSummary) {
                parent.appState.objectDefinitionTarget = ObjectDefinitionTarget(database: info.0, object: info.1)
            }
        }

        @objc private func ctxCopyName(_ sender: NSMenuItem) {
            if let text = sender.representedObject as? String {
                parent.onCopyText(text, "Copied '\(text)'")
            }
        }

        @objc private func ctxSelectDistinct(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? (String, String, String) else { return }
            let conn = parent.appState.connection(for: info.0)
            let colQ = conn?.dialect.quoteIdentifier(info.2) ?? info.2
            let tblQ: String = {
                if let conn, parent.appState.activeProfile?.kind == .mysql {
                    return conn.dialect.qualifiedTableName(table: info.1, schema: info.0)
                }
                return conn?.dialect.quoteIdentifier(info.1) ?? info.1
            }()
            let sql = "SELECT DISTINCT \(colQ)\nFROM \(tblQ)\nLIMIT 100;"
            parent.appState.openNewSQLConsole(database: info.0, initialTitle: "DISTINCT \(info.2)", initialSQL: sql)
        }

        private static func compactCount(_ count: Int64) -> String {
            if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000.0) }
            if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000.0) }
            return "\(count)"
        }
    }
}

// MARK: - AppKit Subclasses

final class SchemaOutlineView: NSOutlineView {
    var onPointerSelectRow: ((_ row: Int) -> Void)?
    var onReturnKey: ((_ openStructure: Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        let clickedDisclosure = clicked >= 0 && frameOfOutlineCell(atRow: clicked).contains(point)
        super.mouseDown(with: event)
        guard clicked >= 0, !clickedDisclosure else { return }
        if event.clickCount == 1 {
            onPointerSelectRow?(clicked)
        } else if event.clickCount == 2 {
            // Double-clicking a database header toggles expansion.
            if let item = item(atRow: clicked), isExpandable(item) && level(forRow: clicked) == 0 {
                if isItemExpanded(item) {
                    collapseItem(item)
                } else {
                    expandItem(item)
                }
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturnKey?(flags.contains(.option))
            return
        }
        super.keyDown(with: event)
    }
}

private final class SidebarCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let trailingField = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 23))
        self.identifier = identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        trailingField.translatesAutoresizingMaskIntoConstraints = false
        trailingField.alignment = .right
        trailingField.textColor = .tertiaryLabelColor
        trailingField.lineBreakMode = .byTruncatingMiddle
        trailingField.maximumNumberOfLines = 1
        trailingField.setContentHuggingPriority(.required, for: .horizontal)
        trailingField.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleField)
        addSubview(trailingField)

        self.imageView = iconView
        self.textField = titleField

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingField.leadingAnchor, constant: -6),

            trailingField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            trailingField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        symbolName: String,
        symbolTint: NSColor,
        title: String,
        titleFont: NSFont,
        titleColor: NSColor,
        trailingText: String?,
        trailingFont: NSFont
    ) {
        let imgConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(imgConfig)
        iconView.contentTintColor = symbolTint

        titleField.stringValue = title
        titleField.font = titleFont
        titleField.textColor = titleColor

        if let trailingText, !trailingText.isEmpty {
            trailingField.stringValue = trailingText
            trailingField.font = trailingFont
            trailingField.isHidden = false
        } else {
            trailingField.stringValue = ""
            trailingField.isHidden = true
        }
    }
}
