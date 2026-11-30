import SwiftUI
import AppKit
import TableForgeCore

struct DatabaseDumpSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum TabMode: String, CaseIterable, Identifiable {
        case exportDump = "Export .sql"
        case restoreSQL = "Restore .sql"
        case crossMigrate = "Cross-DB Migrate"
        var id: String { rawValue }
    }

    @State private var mode: TabMode = .exportDump
    @State private var selectedDatabase: String = ""
    @State private var selectedTables: Set<String> = []
    @State private var includeSchema: Bool = true
    @State private var includeData: Bool = true
    @State private var includeDrop: Bool = false

    @State private var targetConnectionID: UUID?
    @State private var targetSchema: String = ""
    @State private var migrateDropTarget: Bool = false

    @State private var isWorking: Bool = false
    @State private var progressFraction: Double = 0
    @State private var progressTable: String = ""
    @State private var statusInfo: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(appState.t("数据库备份、恢复与跨库迁移", "Backup, Restore & Cross-DB Migration"), systemImage: "externaldrive.badge.timemachine")
                    .font(.headline)
                Spacer()
                Picker("", selection: $mode) {
                    Text(appState.t("导出 .sql 备份", "Export .sql Dump")).tag(TabMode.exportDump)
                    Text(appState.t("导入 .sql 恢复", "Restore .sql Script")).tag(TabMode.restoreSQL)
                    Text(appState.t("跨连接迁移", "Cross-DB Migrate")).tag(TabMode.crossMigrate)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let statusInfo {
                Text(statusInfo)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            if mode == .restoreSQL {
                restoreSection
            } else {
                sourceTablesPicker
                if mode == .exportDump {
                    exportDumpSection
                } else {
                    crossMigrateSection
                }
            }

            if isWorking {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progressFraction)
                    Text(appState.t("正在处理：\(progressTable)...", "Processing: \(progressTable)..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 680, height: 540)
        .onAppear {
            selectedDatabase = appState.activeDatabases.first ?? "main"
            selectAllTables()
            targetConnectionID = appState.profiles.first(where: { $0.id != appState.activeProfile?.id })?.id
        }
        .onChange(of: selectedDatabase) { _, _ in
            selectAllTables()
        }
    }

    private var availableTablesForDB: [String] {
        let objs = appState.objectsByDatabase[selectedDatabase] ?? appState.objects
        return objs.filter { $0.kind == .table }.map(\.name)
    }

    private func selectAllTables() {
        selectedTables = Set(availableTablesForDB)
    }

    private var sourceTablesPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if appState.activeDatabases.count > 1 {
                    Picker(appState.t("源数据库", "Source DB"), selection: $selectedDatabase) {
                        ForEach(appState.activeDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .frame(maxWidth: 240)
                }
                Spacer()
                Button(appState.t("全选", "Select All")) { selectAllTables() }
                    .controlSize(.small)
                Button(appState.t("全不选", "None")) { selectedTables.removeAll() }
                    .controlSize(.small)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), alignment: .leading)], spacing: 6) {
                    ForEach(availableTablesForDB, id: \.self) { tbl in
                        Toggle(tbl, isOn: Binding(
                            get: { selectedTables.contains(tbl) },
                            set: { on in
                                if on { selectedTables.insert(tbl) } else { selectedTables.remove(tbl) }
                            }
                        ))
                        .font(.system(.caption, design: .monospaced))
                    }
                }
                .padding(8)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .frame(maxHeight: 200)
        }
    }

    private var exportDumpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Toggle(appState.t("包含建表结构 (DDL)", "Include Schema (DDL)"), isOn: $includeSchema)
                Toggle(appState.t("包含行数据 (INSERT)", "Include Data (INSERT)"), isOn: $includeData)
                Toggle(appState.t("前置 DROP TABLE IF EXISTS", "DROP TABLE IF EXISTS"), isOn: $includeDrop)
            }
            .font(.callout)

            HStack {
                Text(appState.t("单表最多导出 50,000 行；保存为标准跨引擎 .sql 文件。", "Exports up to 50,000 rows per table as portable .sql."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(appState.t("导出 .sql 备份...", "Export .sql Dump...")) {
                    Task { await runExportDump() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || selectedTables.isEmpty)
            }
        }
    }

    private var restoreSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(appState.t("从本地 .sql 脚本文件批量导入并恢复到当前数据库（在一个事务内执行）。", "Import and execute a local .sql backup file against the active database inside a transaction."))
                .font(.callout)
                .foregroundStyle(.secondary)

            if appState.activeDatabases.count > 1 {
                Picker(appState.t("目标数据库", "Target Database"), selection: $selectedDatabase) {
                    ForEach(appState.activeDatabases, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                .frame(maxWidth: 260)
            }

            Button {
                Task { await runRestoreSQL() }
            } label: {
                Label(appState.t("选择 .sql 文件并恢复执行...", "Choose .sql File & Restore..."), systemImage: "tray.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isWorking || appState.isReadOnlyEffective)

            Spacer()
        }
    }

    private var crossMigrateSection: some View {
        let targets = appState.profiles.filter { $0.id != appState.activeProfile?.id && !$0.isReadOnly && $0.kind != .redis }
        return VStack(alignment: .leading, spacing: 10) {
            if targets.isEmpty {
                Text(appState.t("未找到可用的可写目标连接。请先保存另一个连接后再迁移。", "No writable target connection found. Save another connection first."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Picker(appState.t("目标连接", "Target Connection"), selection: $targetConnectionID) {
                        ForEach(targets) { p in
                            Text("\(p.name) (\(p.kind.displayName) · \(p.environment.shortTag))").tag(Optional(p.id))
                        }
                    }
                    .frame(maxWidth: 360)

                    TextField(appState.t("目标 Schema/库（可选）", "Target Schema/DB (optional)"), text: $targetSchema)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                }

                Toggle(appState.t("目标库若存在同名表先 DROP TABLE IF EXISTS", "Drop target tables if they already exist"), isOn: $migrateDropTarget)
                    .font(.callout)

                HStack {
                    Spacer()
                    Button(appState.t("开始跨库迁移 (\(selectedTables.count) 张表)", "Migrate \(selectedTables.count) Table(s)")) {
                        Task { await runCrossMigration() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || selectedTables.isEmpty || targetConnectionID == nil)
                }
            }
        }
    }

    private func runExportDump() async {
        guard let conn = appState.connection(for: selectedDatabase) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(selectedDatabase)_backup.sql"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isWorking = true
        errorMessage = nil
        statusInfo = nil
        defer { isWorking = false }

        do {
            let sqlDump = try await LogicalDumpEngine.dumpSQL(
                connection: conn,
                database: selectedDatabase,
                tables: selectedTables.sorted(),
                options: LogicalDumpOptions(includeSchema: includeSchema, includeData: includeData, includeDropIfExists: includeDrop)
            ) { tbl, frac in
                Task { @MainActor in
                    self.progressTable = tbl
                    self.progressFraction = frac
                }
            }
            try sqlDump.write(to: url, atomically: true, encoding: .utf8)
            statusInfo = appState.t("已导出至 \(url.lastPathComponent)", "Exported backup to \(url.lastPathComponent)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runRestoreSQL() async {
        guard let conn = appState.connection(for: selectedDatabase) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let script = try String(contentsOf: url, encoding: .utf8)
            let statements = SQLStatementSplitter.split(script)
            guard !statements.isEmpty else { return }

            appState.requestDangerConfirmationIfNeeded(for: statements) {
                Task {
                    isWorking = true
                    defer { isWorking = false }
                    do {
                        if appState.activeProfile?.kind == .mysql, !selectedDatabase.isEmpty {
                            _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(selectedDatabase));")
                        }
                        let affected = try await conn.executeBatch(statements: statements, inTransaction: true)
                        await appState.recordWriteAudit(
                            database: selectedDatabase,
                            sql: "-- Restored \(statements.count) statements from \(url.lastPathComponent)",
                            affectedRows: affected,
                            succeeded: true,
                            errorMessage: nil
                        )
                        statusInfo = appState.t("成功恢复执行 \(statements.count) 条语句", "Restored \(statements.count) SQL statement(s)")
                        await appState.refreshSchema()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runCrossMigration() async {
        guard let targetID = targetConnectionID,
              let targetProfile = appState.profiles.first(where: { $0.id == targetID }),
              let sourceConn = appState.connection(for: selectedDatabase) else { return }

        isWorking = true
        errorMessage = nil
        statusInfo = nil
        defer { isWorking = false }

        do {
            let targetConn = try await appState.openSavedConnectionForMigration(targetProfile)
            defer { Task { await targetConn.close() } }

            let resolvedSchema = targetSchema.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? targetProfile.databaseName
                : targetSchema.trimmingCharacters(in: .whitespacesAndNewlines)

            if targetProfile.kind == .mysql, let resolvedSchema, !resolvedSchema.isEmpty {
                _ = try? await targetConn.execute(sql: "USE \(targetConn.dialect.quoteIdentifier(resolvedSchema));")
            }

            let stmts = try await LogicalDumpEngine.buildMigrationStatements(
                sourceConnection: sourceConn,
                sourceDatabase: selectedDatabase,
                targetDialect: targetConn.dialect,
                targetKind: targetProfile.kind,
                targetSchema: (targetProfile.kind == .mysql) ? resolvedSchema : nil,
                tables: selectedTables.sorted(),
                includeDropTarget: migrateDropTarget
            ) { tbl, frac in
                Task { @MainActor in
                    self.progressTable = tbl
                    self.progressFraction = frac * 0.6
                }
            }

            progressTable = targetProfile.name
            progressFraction = 0.85
            let affected = try await targetConn.executeBatch(statements: stmts, inTransaction: true)
            progressFraction = 1.0
            statusInfo = appState.t("已迁移 \(selectedTables.count) 张表至 \(targetProfile.name)（执行 \(stmts.count) 条语句，影响 \(affected) 行）", "Migrated \(selectedTables.count) table(s) to \(targetProfile.name) (\(stmts.count) statements, \(affected) rows)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
