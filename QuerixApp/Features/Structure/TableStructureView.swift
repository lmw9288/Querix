import SwiftUI
import AppKit
import QuerixCore

struct TableStructureView: View {
    @Environment(AppState.self) private var appState
    let tabID: UUID
    let database: String?
    let tableName: String

    @State private var structure: TableStructure?
    @State private var selectedSection: SectionTab = .columns
    @State private var lastAppliedNavigationRequestID: UUID?
    @State private var columnSearchText: String = ""
    @State private var errorMessage: String?
    @State private var showAddColumnSheet: Bool = false
    @State private var showAddIndexSheet: Bool = false
    @State private var showAddForeignKeySheet: Bool = false
    @State private var renamingColumn: ColumnMetadata?
    @State private var renameTargetName: String = ""
    @State private var pendingAlterSQL: String?

    enum SectionTab: String, CaseIterable {
        case columns = "Columns"
        case indexes = "Indexes"
        case foreignKeys = "Foreign Keys"
        case ddl = "DDL"

        func title(for language: AppLanguage) -> String {
            switch self {
            case .columns: return language.t("列", "Columns")
            case .indexes: return language.t("索引", "Indexes")
            case .foreignKeys: return language.t("外键", "Foreign Keys")
            case .ddl: return "DDL"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(appState.t("结构视图", "Section"), selection: $selectedSection) {
                    ForEach(SectionTab.allCases, id: \.self) { tab in
                        Text(tab.title(for: appState.language)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                if let structure {
                    Menu {
                        Button(appState.t("复制全部列名 (CSV)", "Copy Column Names (CSV)")) {
                            let text = structure.columns.map(\.name).joined(separator: ", ")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            appState.statusMessage = appState.t("已复制 \(structure.columns.count) 个列名", "Copied \(structure.columns.count) column names")
                        }
                        Button(appState.t("生成完整列名 SELECT 查询", "Generate Explicit SELECT Query")) {
                            let conn = appState.connection(for: database)
                            let cols = structure.columns.map { conn?.dialect.quoteIdentifier($0.name) ?? $0.name }.joined(separator: ",\n    ")
                            let target: String = {
                                if let conn, let db = database, appState.activeProfile?.kind == .mysql {
                                    return conn.dialect.qualifiedTableName(table: tableName, schema: db)
                                }
                                return conn?.dialect.quoteIdentifier(tableName) ?? tableName
                            }()
                            appState.openNewSQLConsole(
                                database: database,
                                initialTitle: "SELECT \(tableName)",
                                initialSQL: "SELECT\n    \(cols)\nFROM \(target)\nLIMIT 100;"
                            )
                        }
                    } label: {
                        Label(appState.t("SQL 工具", "SQL Tools"), systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }

                if selectedSection == .columns && !appState.isReadOnlyEffective {
                    Button {
                        showAddColumnSheet = true
                    } label: {
                        Label(appState.t("添加列", "Add Column"), systemImage: "plus")
                    }
                } else if selectedSection == .indexes && !appState.isReadOnlyEffective {
                    Button {
                        showAddIndexSheet = true
                    } label: {
                        Label(appState.t("添加索引", "Add Index"), systemImage: "plus")
                    }
                } else if selectedSection == .foreignKeys && !appState.isReadOnlyEffective && appState.activeProfile?.kind != .sqlite {
                    Button {
                        showAddForeignKeySheet = true
                    } label: {
                        Label(appState.t("添加外键", "Add Foreign Key"), systemImage: "plus")
                    }
                }

                Button {
                    appState.openTableData(tableName, database: database)
                } label: {
                    Label(appState.t("打开数据", "Open Data"), systemImage: "tablecells")
                }

                Button {
                    Task { await loadStructure() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .padding()
            } else if let structure {
                switch selectedSection {
                case .columns:
                    columnsView(structure.columns)
                case .indexes:
                    indexesView(structure.indexes)
                case .foreignKeys:
                    foreignKeysView(structure.foreignKeys)
                case .ddl:
                    ddlView(structure.ddl ?? appState.t("-- DDL 不可用", "-- DDL not available"))
                }
            } else {
                Spacer()
                ProgressView(appState.t("正在加载表结构...", "Loading structure..."))
                Spacer()
            }
        }
        .task(id: tableName) {
            await loadStructure()
        }
        .onAppear {
            applyNavigationRequest(appState.tableStructureNavigationRequest)
        }
        .onChange(of: appState.tableStructureNavigationRequest) { _, request in
            applyNavigationRequest(request)
        }
        .sheet(isPresented: $showAddColumnSheet) {
            AddColumnSheet(tableName: tableName, kind: appState.activeProfile?.kind ?? .sqlite) { op in
                await previewOrExecuteAlter([op])
            }
        }
        .sheet(isPresented: $showAddIndexSheet) {
            AddIndexSheet(
                tableName: tableName,
                columns: structure?.columns.map(\.name) ?? []
            ) { op in
                await previewOrExecuteAlter([op])
            }
        }
        .sheet(isPresented: $showAddForeignKeySheet) {
            AddForeignKeySheet(
                tableName: tableName,
                columns: structure?.columns.map(\.name) ?? [],
                allTables: appState.objects.filter { $0.kind == .table }.map(\.name)
            ) { op in
                await previewOrExecuteAlter([op])
            }
        }
        .sheet(item: $renamingColumn) { col in
            VStack(alignment: .leading, spacing: 12) {
                Text(appState.t("重命名列 '\(col.name)'", "Rename Column '\(col.name)'"))
                    .font(.headline)
                TextField(appState.t("新列名", "New column name"), text: $renameTargetName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(appState.t("取消", "Cancel")) { renamingColumn = nil }
                    Button(appState.t("预览并应用", "Preview & Apply")) {
                        let op = TableAlterOperation.renameColumn(oldName: col.name, newName: renameTargetName)
                        renamingColumn = nil
                        Task { await previewOrExecuteAlter([op]) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameTargetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
            .frame(width: 380)
        }
        .alert(
            appState.t("确认执行 ALTER TABLE？", "Execute ALTER TABLE?"),
            isPresented: Binding(
                get: { pendingAlterSQL != nil },
                set: { if !$0 { pendingAlterSQL = nil } }
            )
        ) {
            Button(appState.t("取消", "Cancel"), role: .cancel) { pendingAlterSQL = nil }
            Button(appState.t("执行", "Execute")) {
                if let sql = pendingAlterSQL {
                    pendingAlterSQL = nil
                    Task { await executeAlterSQL(sql) }
                }
            }
        } message: {
            Text(pendingAlterSQL ?? "")
        }
    }

    private func applyNavigationRequest(_ request: TableStructureNavigationRequest?) {
        guard let request,
              request.tabID == tabID,
              request.id != lastAppliedNavigationRequestID else { return }
        lastAppliedNavigationRequestID = request.id
        switch request.section {
        case .columns:
            selectedSection = .columns
        case .indexes:
            selectedSection = .indexes
        }
    }

    private func columnsView(_ columns: [ColumnMetadata]) -> some View {
        let q = columnSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visibleColumns = q.isEmpty ? columns : columns.filter {
            $0.name.lowercased().contains(q) || $0.declaredType.lowercased().contains(q)
        }
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(appState.t("筛选 \(columns.count) 个列...", "Filter \(columns.count) columns..."), text: $columnSearchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !columnSearchText.isEmpty {
                    Button {
                        columnSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            Divider()

            Table(visibleColumns) {
            TableColumn(appState.t("列名", "Name")) { col in
                HStack(spacing: 4) {
                    if col.isPrimaryKey {
                        Image(systemName: "key.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Text(col.name)
                        .font(.system(.body, design: .monospaced))
                }
            }
            TableColumn(appState.t("类型", "Type")) { col in
                Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                    .font(.system(.body, design: .monospaced))
            }
            TableColumn(appState.t("可空", "Nullable")) { col in
                Text(col.isNullable ? appState.t("是", "YES") : appState.t("否", "NO"))
                    .foregroundStyle(col.isNullable ? .secondary : .primary)
            }
            TableColumn(appState.t("默认值", "Default")) { col in
                Text(col.defaultValue ?? "—")
                    .foregroundStyle(col.defaultValue == nil ? .tertiary : .primary)
                    .font(.system(.body, design: .monospaced))
            }
            TableColumn(appState.t("操作", "Actions")) { col in
                if !appState.isReadOnlyEffective {
                    HStack(spacing: 8) {
                        Button(appState.t("重命名", "Rename")) {
                            renameTargetName = col.name
                            renamingColumn = col
                        }
                        .buttonStyle(.borderless)

                        if !col.isPrimaryKey {
                            Button(appState.t("删除", "Drop"), role: .destructive) {
                                Task { await previewOrExecuteAlter([.dropColumn(name: col.name)]) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } else {
                    Text(appState.t("只读锁定", "Locked"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        }
    }

    private func indexesView(_ indexes: [IndexMetadata]) -> some View {
        Group {
            if indexes.isEmpty {
                ContentUnavailableView(appState.t("暂无索引", "No Indexes"), systemImage: "bolt.horizontal")
            } else {
                Table(indexes) {
                    TableColumn(appState.t("索引名", "Name")) { idx in
                        Text(idx.name).font(.system(.body, design: .monospaced))
                    }
                    TableColumn(appState.t("唯一性", "Unique")) { idx in
                        Text(idx.isUnique ? appState.t("唯一", "UNIQUE") : appState.t("否", "NO"))
                    }
                    TableColumn(appState.t("包含列", "Columns")) { idx in
                        Text(idx.columns.joined(separator: ", "))
                    }
                    TableColumn("DDL") { idx in
                        Text(idx.ddl ?? "—")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    TableColumn(appState.t("操作", "Actions")) { idx in
                        if !appState.isReadOnlyEffective && !idx.name.uppercased().hasPrefix("PRIMARY") && !idx.name.hasPrefix("sqlite_autoindex_") {
                            Button(appState.t("删除", "Drop"), role: .destructive) {
                                Task { await previewOrExecuteAlter([.dropIndex(name: idx.name)]) }
                            }
                            .buttonStyle(.borderless)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 60, ideal: 75)
                }
            }
        }
    }

    private func foreignKeysView(_ fks: [ForeignKeyMetadata]) -> some View {
        Group {
            if fks.isEmpty {
                ContentUnavailableView(appState.t("暂无外键", "No Foreign Keys"), systemImage: "link")
            } else {
                Table(fks) {
                    TableColumn(appState.t("当前列", "Column")) { fk in
                        Text(fk.fromColumn).font(.system(.body, design: .monospaced))
                    }
                    TableColumn(appState.t("关联表列", "References")) { fk in
                        Button {
                            appState.openTableData(fk.toTable, database: database)
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(fk.toTable).\(fk.toColumn)")
                                    .font(.system(.body, design: .monospaced))
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption2)
                            }
                        }
                        .buttonStyle(.link)
                        .help(appState.t("打开 \(fk.toTable) 数据", "Open \(fk.toTable) data"))
                    }
                    TableColumn(appState.t("更新规则", "On Update"), value: \.onUpdate)
                    TableColumn(appState.t("删除规则", "On Delete"), value: \.onDelete)
                }
            }
        }
    }

    private func ddlView(_ ddl: String) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack {
                Spacer()
                Button(appState.t("复制 DDL", "Copy DDL")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ddl, forType: .string)
                }
            }
            .padding([.top, .trailing], 12)

            ScrollView {
                Text(ddl)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    private func loadStructure() async {
        guard let conn = appState.connection(for: database) else { return }
        errorMessage = nil
        do {
            structure = try await conn.describeTable(
                database: database,
                table: tableName
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func previewOrExecuteAlter(_ operations: [TableAlterOperation]) async {
        guard let conn = appState.connection(for: database),
              let kind = appState.activeProfile?.kind else { return }
        do {
            let sqls = try TableAlterSQLBuilder.buildSQL(
                table: tableName,
                schema: (kind == .mysql) ? database : nil,
                operations: operations,
                dialect: conn.dialect,
                kind: kind
            )
            pendingAlterSQL = sqls.joined(separator: "\n")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeAlterSQL(_ sql: String) async {
        guard let conn = appState.connection(for: database) else { return }
        errorMessage = nil
        do {
            let statements = SQLStatementSplitter.split(sql)
            _ = try await conn.executeBatch(statements: statements, inTransaction: true)
            await loadStructure()
            await appState.refreshSchema()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AddColumnSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let tableName: String
    let kind: DatabaseKind
    let onSubmit: (TableAlterOperation) async -> Void

    @State private var columnName: String = ""
    @State private var columnType: String = "TEXT"
    @State private var isNullable: Bool = true
    @State private var defaultValue: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("向 \(tableName) 添加列", "Add Column to \(tableName)"))
                .font(.headline)

            Form {
                TextField(appState.t("列名", "Column Name"), text: $columnName)
                TextField(appState.t("数据类型", "Data Type"), text: $columnType, prompt: Text(kind == .postgresql ? "TEXT / INTEGER / BOOLEAN" : "TEXT / VARCHAR(255) / INT"))
                Toggle(appState.t("允许为空 (Nullable)", "Nullable"), isOn: $isNullable)
                TextField(appState.t("默认值（SQL 字面量，如 0 或 'active'）", "Default Value (SQL literal, e.g. 0 or 'active')"), text: $defaultValue)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                Button(appState.t("预览 SQL", "Preview SQL")) {
                    let op = TableAlterOperation.addColumn(
                        name: columnName,
                        type: columnType,
                        isNullable: isNullable,
                        defaultValue: defaultValue.isEmpty ? nil : defaultValue
                    )
                    Task {
                        await onSubmit(op)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            .disabled(columnName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || columnType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 440, height: 300)
    }
}

private struct AddIndexSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let tableName: String
    let columns: [String]
    let onSubmit: (TableAlterOperation) async -> Void

    @State private var indexName: String = ""
    @State private var selectedColumns: [String] = []
    @State private var isUnique: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("为 \(tableName) 创建索引", "Create Index on \(tableName)"))
                .font(.headline)

            TextField(appState.t("索引名（如 idx_\(tableName)_col）", "Index name"), text: $indexName)
                .textFieldStyle(.roundedBorder)

            Toggle(appState.t("唯一索引 (UNIQUE)", "Unique Index"), isOn: $isUnique)

            Text(appState.t("选择索引列（按选择顺序）", "Select Index Columns (in order)"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            List(columns, id: \.self) { col in
                let checked = selectedColumns.contains(col)
                HStack {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                    Text(col).font(.system(.callout, design: .monospaced))
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let idx = selectedColumns.firstIndex(of: col) {
                        selectedColumns.remove(at: idx)
                    } else {
                        selectedColumns.append(col)
                    }
                    if indexName.isEmpty || indexName.hasPrefix("idx_\(tableName)_") {
                        indexName = "idx_\(tableName)_\(selectedColumns.joined(separator: "_"))"
                    }
                }
            }
            .listStyle(.bordered)
            .frame(height: 170)

            HStack {
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                Button(appState.t("预览 SQL", "Preview SQL")) {
                    let op = TableAlterOperation.createIndex(name: indexName, columns: selectedColumns, isUnique: isUnique)
                    Task {
                        await onSubmit(op)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(indexName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedColumns.isEmpty)
            }
        }
        .padding()
        .frame(width: 440, height: 390)
    }
}

private struct AddForeignKeySheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let tableName: String
    let columns: [String]
    let allTables: [String]
    let onSubmit: (TableAlterOperation) async -> Void

    @State private var constraintName: String = ""
    @State private var sourceColumn: String = ""
    @State private var refTable: String = ""
    @State private var refColumn: String = "id"
    @State private var onDelete: String = "CASCADE"
    @State private var onUpdate: String = "CASCADE"

    private let ruleOptions = ["NO ACTION", "RESTRICT", "CASCADE", "SET NULL"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("为 \(tableName) 添加外键", "Add Foreign Key to \(tableName)"))
                .font(.headline)

            Form {
                TextField(appState.t("约束名（可选）", "Constraint Name (Optional)"), text: $constraintName)
                Picker(appState.t("本表列", "Source Column"), selection: $sourceColumn) {
                    ForEach(columns, id: \.self) { Text($0).tag($0) }
                }
                Picker(appState.t("引用表", "Referenced Table"), selection: $refTable) {
                    ForEach(allTables, id: \.self) { Text($0).tag($0) }
                }
                TextField(appState.t("引用列名", "Referenced Column"), text: $refColumn)
                Picker("ON UPDATE", selection: $onUpdate) {
                    ForEach(ruleOptions, id: \.self) { Text($0).tag($0) }
                }
                Picker("ON DELETE", selection: $onDelete) {
                    ForEach(ruleOptions, id: \.self) { Text($0).tag($0) }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                Button(appState.t("预览 SQL", "Preview SQL")) {
                    let op = TableAlterOperation.addForeignKey(
                        constraintName: constraintName.isEmpty ? nil : constraintName,
                        column: sourceColumn,
                        refTable: refTable,
                        refColumn: refColumn,
                        onUpdate: onUpdate,
                        onDelete: onDelete
                    )
                    Task {
                        await onSubmit(op)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sourceColumn.isEmpty || refTable.isEmpty || refColumn.isEmpty)
            }
        }
        .padding()
        .frame(width: 460, height: 390)
        .onAppear {
            sourceColumn = columns.first ?? ""
            refTable = allTables.first(where: { $0 != tableName }) ?? allTables.first ?? ""
        }
    }
}
