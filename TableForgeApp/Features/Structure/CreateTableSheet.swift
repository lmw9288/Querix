import SwiftUI
import TableForgeCore

struct CreateTableSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var tableName: String = ""
    @State private var selectedDatabase: String?
    @State private var columns: [TableColumnDraft] = [
        TableColumnDraft(name: "id", dataType: "INTEGER", isPrimaryKey: true, isAutoIncrement: true, isNullable: false),
        TableColumnDraft(name: "name", dataType: "TEXT", isPrimaryKey: false, isAutoIncrement: false, isNullable: false),
        TableColumnDraft(name: "created_at", dataType: "TEXT", isPrimaryKey: false, isAutoIncrement: false, isNullable: true)
    ]
    @State private var errorMessage: String?
    @State private var isExecuting: Bool = false

    private var kind: DatabaseKind { appState.activeProfile?.kind ?? .sqlite }

    private var commonTypes: [String] {
        switch kind {
        case .sqlite: return ["INTEGER", "TEXT", "REAL", "BLOB", "NUMERIC"]
        case .mysql: return ["BIGINT", "INT", "VARCHAR(255)", "TEXT", "DOUBLE", "DECIMAL(10,2)", "TINYINT(1)", "DATETIME", "JSON"]
        case .postgresql, .duckdb: return ["BIGINT", "INTEGER", "TEXT", "VARCHAR(255)", "DOUBLE PRECISION", "NUMERIC(10,2)", "BOOLEAN", "TIMESTAMPTZ", "JSONB", "UUID"]
        case .clickhouse: return ["UInt64", "Int64", "Int32", "String", "Float64", "Decimal(10,2)", "Bool", "DateTime", "UUID"]
        case .redis, .mongodb: return ["TEXT", "INTEGER", "DOUBLE"]
        }
    }

    private var previewSQL: String {
        guard let conn = appState.connection(for: selectedDatabase ?? appState.activeDatabases.first) else {
            return "-- No active connection"
        }
        let targetDB = selectedDatabase ?? appState.activeDatabases.first
        let schema = (kind == .mysql) ? targetDB : nil
        do {
            return try TableCreateSQLBuilder.buildCreateTableSQL(
                table: tableName.isEmpty ? "new_table" : tableName,
                schema: schema,
                columns: columns,
                dialect: conn.dialect,
                kind: kind
            )
        } catch {
            return "-- \(error.localizedDescription)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("可视化新建数据表", "Create New Table"), systemImage: "tablecells.badge.ellipsis")
                    .font(.headline)
                Spacer()
                Button(appState.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    TextField(appState.t("表名...", "Table name..."), text: $tableName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)

                    if appState.activeDatabases.count > 1 {
                        Picker(appState.t("数据库", "Database"), selection: Binding(
                            get: { selectedDatabase ?? appState.activeDatabases.first ?? "" },
                            set: { selectedDatabase = $0 }
                        )) {
                            ForEach(appState.activeDatabases, id: \.self) { db in
                                Text(db).tag(db)
                            }
                        }
                        .frame(maxWidth: 180)
                    }

                    Spacer()

                    Button {
                        columns.append(TableColumnDraft(name: "col_\(columns.count + 1)", dataType: commonTypes.first ?? "TEXT"))
                    } label: {
                        Label(appState.t("添加列", "Add Column"), systemImage: "plus")
                    }
                }

                List {
                    ForEach($columns) { $col in
                        HStack(spacing: 8) {
                            TextField(appState.t("列名", "Name"), text: $col.name)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 140)

                            TextField(appState.t("类型", "Type"), text: $col.dataType)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 125)

                            Menu {
                                ForEach(commonTypes, id: \.self) { t in
                                    Button(t) { col.dataType = t }
                                }
                            } label: {
                                Image(systemName: "chevron.down.circle")
                            }
                            .menuStyle(.borderlessButton)

                            Toggle("PK", isOn: $col.isPrimaryKey)
                                .toggleStyle(.checkbox)
                            Toggle(appState.t("自增", "AI"), isOn: $col.isAutoIncrement)
                                .toggleStyle(.checkbox)
                                .disabled(!col.isPrimaryKey)
                            Toggle(appState.t("可空", "Null"), isOn: $col.isNullable)
                                .toggleStyle(.checkbox)
                                .disabled(col.isPrimaryKey)

                            TextField(appState.t("默认值", "Default"), text: $col.defaultValue)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 95)

                            Button {
                                columns.removeAll { $0.id == col.id }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .disabled(columns.count <= 1)
                        }
                    }
                }
                .listStyle(.bordered)
                .frame(height: 220)

                Text(appState.t("DDL 预览", "DDL Preview"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(previewSQL)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 110)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding()

            Divider()

            HStack {
                Spacer()
                Button {
                    Task { await executeCreateTable() }
                } label: {
                    if isExecuting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(appState.t("执行建表", "Create Table"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExecuting || tableName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isReadOnlyEffective)
            }
            .padding()
        }
        .frame(width: 820, height: 560)
        .onAppear {
            selectedDatabase = appState.activeDatabases.first
        }
    }

    private func executeCreateTable() async {
        let targetDB = selectedDatabase ?? appState.activeDatabases.first
        guard let conn = appState.connection(for: targetDB) else { return }
        isExecuting = true
        errorMessage = nil
        defer { isExecuting = false }
        do {
            let schema = (kind == .mysql) ? targetDB : nil
            let sql = try TableCreateSQLBuilder.buildCreateTableSQL(
                table: tableName,
                schema: schema,
                columns: columns,
                dialect: conn.dialect,
                kind: kind
            )
            _ = try await conn.execute(sql: sql)
            await appState.refreshSchema()
            appState.openTableData(tableName.trimmingCharacters(in: .whitespacesAndNewlines), database: targetDB)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
