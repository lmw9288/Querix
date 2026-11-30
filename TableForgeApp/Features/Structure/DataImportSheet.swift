import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TableForgeCore

struct DataImportSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum TargetMode: String, CaseIterable, Identifiable {
        case existingTable
        case newTable
        var id: String { rawValue }
    }

    @State private var selectedFileURL: URL?
    @State private var dataset: ParsedImportDataset?
    @State private var targetMode: TargetMode = .newTable
    @State private var selectedDatabase: String?
    @State private var targetTableName: String = ""
    @State private var selectedExistingTable: String = ""
    @State private var batchSize: Int = 100
    @State private var isImporting: Bool = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var availableTables: [String] {
        let db = selectedDatabase ?? appState.activeDatabases.first
        let objs = db.flatMap { appState.objectsByDatabase[$0] } ?? appState.objects
        return objs.filter { $0.kind == .table }.map(\.name)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("CSV / JSON 数据导入向导", "CSV / JSON Data Import"), systemImage: "square.and.arrow.down")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button(appState.t("选择 CSV / JSON 文件...", "Choose CSV / JSON File...")) {
                        pickImportFile()
                    }
                    .buttonStyle(.borderedProminent)

                    if let url = selectedFileURL {
                        Text(url.lastPathComponent)
                            .font(.callout.weight(.medium))
                    } else {
                        Text(appState.t("支持标准 CSV（逗号/分号/制表符）或 JSON 对象数组", "Supports CSV (comma/semicolon/tab) or JSON array of objects"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let dataset {
                    HStack(spacing: 12) {
                        Picker("", selection: $targetMode) {
                            Text(appState.t("导入到新建表", "Create New Table")).tag(TargetMode.newTable)
                            Text(appState.t("追加到已有表", "Append to Existing Table")).tag(TargetMode.existingTable)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)

                        if appState.activeDatabases.count > 1 {
                            Picker(appState.t("数据库", "DB"), selection: Binding(
                                get: { selectedDatabase ?? appState.activeDatabases.first ?? "" },
                                set: { selectedDatabase = $0 }
                            )) {
                                ForEach(appState.activeDatabases, id: \.self) { db in
                                    Text(db).tag(db)
                                }
                            }
                            .frame(maxWidth: 160)
                        }

                        if targetMode == .newTable {
                            TextField(appState.t("新表名", "New table name"), text: $targetTableName)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 220)
                        } else if !availableTables.isEmpty {
                            Picker(appState.t("目标表", "Table"), selection: $selectedExistingTable) {
                                ForEach(availableTables, id: \.self) { t in
                                    Text(t).tag(t)
                                }
                            }
                            .frame(maxWidth: 220)
                        }

                        Picker(appState.t("批大小", "Batch"), selection: $batchSize) {
                            Text("50").tag(50)
                            Text("100").tag(100)
                            Text("250").tag(250)
                            Text("500").tag(500)
                        }
                        .frame(width: 100)
                    }

                    Text(appState.t("预览：共 \(dataset.totalRows) 行 × \(dataset.columns.count) 列", "Preview: \(dataset.totalRows) rows × \(dataset.columns.count) columns"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    FastDataGridView(
                        result: QueryResult(
                            columns: zip(dataset.columns, dataset.inferredTypes).map { ColumnMetadata(name: $0.0, declaredType: $0.1) },
                            rows: Array(dataset.rows.prefix(50))
                        ),
                        pendingChanges: nil,
                        sortOrder: nil,
                        isEditable: false,
                        onEditCell: nil,
                        onToggleDeleteRow: nil,
                        language: appState.language
                    )
                    .frame(minHeight: 220)
                } else {
                    ContentUnavailableView(
                        appState.t("请先选择导入文件", "Select a File to Import"),
                        systemImage: "doc.badge.plus",
                        description: Text(appState.t("支持自动识别分隔符、列数据类型，并在事务内批量写入数据库。", "Automatically detects delimiter and column types, then inserts in a transaction."))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(.green)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding()

            Divider()

            HStack {
                Spacer()
                Button {
                    Task { await runImport() }
                } label: {
                    if isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(appState.t("开始导入", "Start Import"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isImporting || dataset == nil || appState.isReadOnlyEffective || resolvedTableName.isEmpty)
            }
            .padding()
        }
        .frame(width: 820, height: 560)
        .onAppear {
            selectedDatabase = appState.activeDatabases.first
            selectedExistingTable = availableTables.first ?? ""
        }
    }

    private var resolvedTableName: String {
        switch targetMode {
        case .newTable: return targetTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        case .existingTable: return selectedExistingTable
        }
    }

    private func pickImportFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .json, .plainText, .tabSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            selectedFileURL = url
            errorMessage = nil
            statusMessage = nil
            do {
                let data = try Data(contentsOf: url)
                if url.pathExtension.lowercased() == "json" {
                    dataset = try CSVJSONImporter.parseJSON(data)
                } else {
                    let text = String(decoding: data, as: UTF8.self)
                    dataset = try CSVJSONImporter.parseCSV(text)
                }
                if targetTableName.isEmpty {
                    targetTableName = url.deletingPathExtension().lastPathComponent
                        .replacingOccurrences(of: " ", with: "_")
                        .replacingOccurrences(of: "-", with: "_")
                }
                if selectedExistingTable.isEmpty {
                    selectedExistingTable = availableTables.first ?? ""
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runImport() async {
        guard let dataset,
              let kind = appState.activeProfile?.kind,
              let conn = appState.connection(for: selectedDatabase ?? appState.activeDatabases.first) else {
            return
        }
        let targetDB = selectedDatabase ?? appState.activeDatabases.first
        let schema = (kind == .mysql) ? targetDB : nil
        let table = resolvedTableName
        guard !table.isEmpty else { return }

        isImporting = true
        errorMessage = nil
        statusMessage = nil
        defer { isImporting = false }

        do {
            var statements: [String] = []
            if targetMode == .newTable {
                let drafts = zip(dataset.columns, dataset.inferredTypes).map {
                    TableColumnDraft(name: $0.0, dataType: $0.1, isNullable: true)
                }
                let ddl = try TableCreateSQLBuilder.buildCreateTableSQL(
                    table: table,
                    schema: schema,
                    columns: drafts,
                    dialect: conn.dialect,
                    kind: kind
                )
                statements.append(ddl)
            }
            let inserts = try CSVJSONImporter.buildInsertStatements(
                table: table,
                schema: schema,
                targetColumns: dataset.columns,
                rows: dataset.rows,
                dialect: conn.dialect,
                batchSize: batchSize
            )
            statements.append(contentsOf: inserts)
            _ = try await conn.executeBatch(statements: statements, inTransaction: true)
            await appState.refreshSchema()
            statusMessage = appState.t("成功导入 \(dataset.totalRows) 行到表 \(table)", "Successfully imported \(dataset.totalRows) row(s) into \(table)")
            appState.openTableData(table, database: targetDB)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
