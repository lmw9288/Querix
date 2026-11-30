import SwiftUI
import AppKit
import TableForgeCore

struct TableStructureView: View {
    @Environment(AppState.self) private var appState
    let database: String?
    let tableName: String

    @State private var structure: TableStructure?
    @State private var selectedSection: SectionTab = .columns
    @State private var columnSearchText: String = ""
    @State private var errorMessage: String?
    @State private var showAddColumnSheet: Bool = false
    @State private var renamingColumn: ColumnMetadata?
    @State private var renameTargetName: String = ""
    @State private var pendingAlterSQL: String?

    enum SectionTab: String, CaseIterable {
        case columns = "Columns"
        case indexes = "Indexes"
        case foreignKeys = "Foreign Keys"
        case ddl = "DDL"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Section", selection: $selectedSection) {
                    ForEach(SectionTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                if let structure {
                    Menu {
                        Button("Copy Column Names (CSV)") {
                            let text = structure.columns.map(\.name).joined(separator: ", ")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            appState.statusMessage = "Copied \(structure.columns.count) column names"
                        }
                        Button("Generate Explicit SELECT Query") {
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
                        Label("SQL Tools", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }

                if selectedSection == .columns && !appState.isReadOnlyEffective {
                    Button {
                        showAddColumnSheet = true
                    } label: {
                        Label("Add Column", systemImage: "plus")
                    }
                }

                Button {
                    appState.openTableData(tableName, database: database)
                } label: {
                    Label("Open Data", systemImage: "tablecells")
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
                    ddlView(structure.ddl ?? "-- DDL not available")
                }
            } else {
                Spacer()
                ProgressView("Loading structure...")
                Spacer()
            }
        }
        .task(id: tableName) {
            await loadStructure()
        }
        .sheet(isPresented: $showAddColumnSheet) {
            AddColumnSheet(tableName: tableName, kind: appState.activeProfile?.kind ?? .sqlite) { op in
                await previewOrExecuteAlter([op])
            }
        }
        .sheet(item: $renamingColumn) { col in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename Column '\(col.name)'")
                    .font(.headline)
                TextField("New column name", text: $renameTargetName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { renamingColumn = nil }
                    Button("Preview & Apply") {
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
            "Execute ALTER TABLE?",
            isPresented: Binding(
                get: { pendingAlterSQL != nil },
                set: { if !$0 { pendingAlterSQL = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { pendingAlterSQL = nil }
            Button("Execute") {
                if let sql = pendingAlterSQL {
                    pendingAlterSQL = nil
                    Task { await executeAlterSQL(sql) }
                }
            }
        } message: {
            Text(pendingAlterSQL ?? "")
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
                TextField("Filter \(columns.count) columns...", text: $columnSearchText)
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
            TableColumn("Name") { col in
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
            TableColumn("Type") { col in
                Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                    .font(.system(.body, design: .monospaced))
            }
            TableColumn("Nullable") { col in
                Text(col.isNullable ? "YES" : "NO")
                    .foregroundStyle(col.isNullable ? .secondary : .primary)
            }
            TableColumn("Default") { col in
                Text(col.defaultValue ?? "—")
                    .foregroundStyle(col.defaultValue == nil ? .tertiary : .primary)
                    .font(.system(.body, design: .monospaced))
            }
            TableColumn("Actions") { col in
                if !appState.isReadOnlyEffective {
                    HStack(spacing: 8) {
                        Button("Rename") {
                            renameTargetName = col.name
                            renamingColumn = col
                        }
                        .buttonStyle(.borderless)

                        if !col.isPrimaryKey {
                            Button("Drop", role: .destructive) {
                                Task { await previewOrExecuteAlter([.dropColumn(name: col.name)]) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } else {
                    Text("Locked")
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
                ContentUnavailableView("No Indexes", systemImage: "bolt.horizontal")
            } else {
                Table(indexes) {
                    TableColumn("Name") { idx in
                        Text(idx.name).font(.system(.body, design: .monospaced))
                    }
                    TableColumn("Unique") { idx in
                        Text(idx.isUnique ? "UNIQUE" : "NO")
                    }
                    TableColumn("Columns") { idx in
                        Text(idx.columns.joined(separator: ", "))
                    }
                    TableColumn("DDL") { idx in
                        Text(idx.ddl ?? "—")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func foreignKeysView(_ fks: [ForeignKeyMetadata]) -> some View {
        Group {
            if fks.isEmpty {
                ContentUnavailableView("No Foreign Keys", systemImage: "link")
            } else {
                Table(fks) {
                    TableColumn("Column") { fk in
                        Text(fk.fromColumn).font(.system(.body, design: .monospaced))
                    }
                    TableColumn("References") { fk in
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
                        .help("Open \(fk.toTable) data")
                    }
                    TableColumn("On Update", value: \.onUpdate)
                    TableColumn("On Delete", value: \.onDelete)
                }
            }
        }
    }

    private func ddlView(_ ddl: String) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack {
                Spacer()
                Button("Copy DDL") {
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
            Text("Add Column to \(tableName)")
                .font(.headline)

            Form {
                TextField("Column Name", text: $columnName)
                TextField("Data Type", text: $columnType, prompt: Text(kind == .postgresql ? "TEXT / INTEGER / BOOLEAN" : "TEXT / VARCHAR(255) / INT"))
                Toggle("Nullable", isOn: $isNullable)
                TextField("Default Value (SQL literal, e.g. 0 or 'active')", text: $defaultValue)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Preview SQL") {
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
