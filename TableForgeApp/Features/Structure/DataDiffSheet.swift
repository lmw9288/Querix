import SwiftUI
import AppKit
import TableForgeCore
import DriverSQLite
import DriverMySQL
import DriverPostgres

struct DataDiffSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var sourceProfileID: UUID?
    @State private var sourceDatabase: String = ""
    @State private var sourceTable: String = ""

    @State private var targetProfileID: UUID?
    @State private var targetDatabase: String = ""
    @State private var targetTable: String = ""
    @State private var targetTables: [String] = []
    @State private var targetDatabases: [String] = []

    @State private var keyColumnsText: String = ""
    @State private var maxRows: Int = 2000
    @State private var includeDeletes: Bool = false
    @State private var showOnlyChanges: Bool = true

    @State private var isComparing: Bool = false
    @State private var isExecutingSync: Bool = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var diffSummary: DataDiffSummary?
    @State private var syncSQL: String = ""

    private var sourceTables: [String] {
        appState.objects
            .filter { $0.kind == .table }
            .map(\.name)
            .sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("表数据逐行对比与同步 (Data Diff)", "Table Data Diff & Sync"), systemImage: "arrow.left.arrow.right.square")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
            }
            .padding()

            Divider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(appState.t("源表（基准 Source）", "Source Table (Baseline)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        if appState.activeDatabases.count > 1 {
                            Picker("SrcDB", selection: $sourceDatabase) {
                                ForEach(appState.activeDatabases, id: \.self) { db in
                                    Text(db).tag(db)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        }
                        Picker("SrcTbl", selection: $sourceTable) {
                            ForEach(sourceTables, id: \.self) { t in
                                Text(t).tag(t)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: sourceTable) { _, newTbl in
                            inferPrimaryKey(for: newTbl)
                            if targetTable.isEmpty || targetTables.contains(newTbl) {
                                targetTable = newTbl
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    Text(appState.t("目标表（待同步 Target）", "Target Table (To Sync)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Picker("TgtConn", selection: $targetProfileID) {
                            ForEach(appState.profiles.filter { $0.kind != .redis }) { prof in
                                Text(prof.name).tag(Optional(prof.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 150)
                        .onChange(of: targetProfileID) { _, _ in
                            Task { await loadTargetCatalog() }
                        }

                        if targetDatabases.count > 1 {
                            Picker("TgtDB", selection: $targetDatabase) {
                                ForEach(targetDatabases, id: \.self) { db in
                                    Text(db).tag(db)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 110)
                            .onChange(of: targetDatabase) { _, _ in
                                Task { await loadTargetTables() }
                            }
                        }

                        Picker("TgtTbl", selection: $targetTable) {
                            ForEach(targetTables, id: \.self) { t in
                                Text(t).tag(t)
                            }
                        }
                        .labelsHidden()
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 6) {
                    Text(appState.t("对比主键与选项", "Key Columns & Limit"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TextField(appState.t("主键列名（逗号分隔）", "id, tenant_id"), text: $keyColumnsText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                        Picker("Limit", selection: $maxRows) {
                            Text("1,000").tag(1000)
                            Text("5,000").tag(5000)
                            Text("10,000").tag(10_000)
                        }
                        .labelsHidden()
                        .frame(width: 90)
                        Button {
                            Task { await runDataDiff() }
                        } label: {
                            if isComparing {
                                ProgressView().controlSize(.small)
                            } else {
                                Label(appState.t("开始对比", "Compare"), systemImage: "play.fill")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isComparing || sourceTable.isEmpty || targetTable.isEmpty)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(errorMessage).font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
            }

            if let statusMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(statusMessage).font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.08))
            }

            Divider()

            if let diffSummary {
                HSplitView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 10) {
                            statBadge(appState.t("完全一致", "Identical"), diffSummary.identicalCount, .secondary)
                            statBadge(appState.t("字段差异", "Modified"), diffSummary.modifiedCount, .orange)
                            statBadge(appState.t("目标缺失", "Missing in Target"), diffSummary.missingInTargetCount, .green)
                            statBadge(appState.t("目标多余", "Extra in Target"), diffSummary.addedInTargetCount, .red)
                            Spacer()
                            Toggle(appState.t("仅看差异行", "Changes Only"), isOn: $showOnlyChanges)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(10)

                        Divider()

                        let displayed = showOnlyChanges
                            ? diffSummary.rows.filter { $0.status != .identical }
                            : diffSummary.rows

                        if displayed.isEmpty {
                            ContentUnavailableView(
                                appState.t("两张表数据完全一致", "Rows Match Identically"),
                                systemImage: "checkmark.seal.fill"
                            )
                        } else {
                            List(displayed.prefix(500)) { row in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        statusPill(row.status)
                                        Text("KEY: \(row.keyDisplay)")
                                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                                        Spacer()
                                    }

                                    if row.status == .modified, let sRow = row.sourceRow, let tRow = row.targetRow {
                                        ForEach(row.changedColumnIndices.sorted(), id: \.self) { colIdx in
                                            HStack(spacing: 6) {
                                                Text(diffSummary.columns[colIdx])
                                                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                                    .frame(minWidth: 90, alignment: .leading)
                                                Text(tRow[colIdx].displayText)
                                                    .font(.system(.caption2, design: .monospaced))
                                                    .foregroundStyle(.red)
                                                    .strikethrough()
                                                Image(systemName: "arrow.right")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                Text(sRow[colIdx].displayText)
                                                    .font(.system(.caption2, design: .monospaced))
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                    } else if let previewRow = row.sourceRow ?? row.targetRow {
                                        let pairs = zip(diffSummary.columns, previewRow).prefix(5).map { "\($0)=\($1.displayText)" }.joined(separator: "  |  ")
                                        Text(pairs)
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .listStyle(.inset)
                        }
                    }
                    .frame(minWidth: 460)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(appState.t("目标库同步 SQL", "Sync Migration SQL"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Toggle(appState.t("包含 DELETE", "Include DELETE"), isOn: $includeDeletes)
                                .toggleStyle(.checkbox)
                                .controlSize(.small)
                                .onChange(of: includeDeletes) { _, _ in
                                    regenerateSyncSQL()
                                }
                        }

                        TextEditor(text: .constant(syncSQL))
                            .font(.system(size: 11.5, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        HStack(spacing: 8) {
                            Button(appState.t("复制 SQL", "Copy SQL")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(syncSQL, forType: .string)
                                statusMessage = appState.t("已复制同步脚本。", "Copied sync SQL.")
                            }
                            .controlSize(.small)

                            Button(appState.t("在 SQL 控制台打开", "Open in SQL Tab")) {
                                appState.openNewSQLConsole(database: sourceDatabase, initialTitle: "DataSync", initialSQL: syncSQL)
                                dismiss()
                            }
                            .controlSize(.small)

                            Spacer()

                            Button {
                                Task { await executeSyncOnTarget() }
                            } label: {
                                if isExecutingSync {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label(appState.t("执行同步到目标表", "Apply to Target"), systemImage: "bolt.fill")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                            .disabled(isExecutingSync || syncSQL.hasPrefix("--"))
                        }
                    }
                    .padding(12)
                    .frame(minWidth: 340, idealWidth: 410)
                }
            } else {
                Spacer()
                ContentUnavailableView(
                    appState.t("选择源表和目标表开始逐行对比", "Select Source & Target Tables to Diff Rows"),
                    systemImage: "tablecells.badge.ellipsis"
                )
                Spacer()
            }
        }
        .frame(width: 1020, height: 640)
        .task {
            sourceProfileID = appState.activeProfile?.id
            sourceDatabase = appState.activeDatabases.first ?? ""
            if let first = sourceTables.first {
                sourceTable = first
                inferPrimaryKey(for: first)
            }
            if targetProfileID == nil {
                targetProfileID = appState.activeProfile?.id
                await loadTargetCatalog()
            }
        }
    }

    private func inferPrimaryKey(for tableName: String) {
        if let cols = appState.cachedColumns(database: sourceDatabase, table: tableName) {
            let pks = cols.filter(\.isPrimaryKey).map(\.name)
            if !pks.isEmpty {
                keyColumnsText = pks.joined(separator: ", ")
            } else if let firstCol = cols.first?.name {
                keyColumnsText = firstCol
            }
        }
    }

    private func loadTargetCatalog() async {
        guard let targetProfileID,
              let prof = appState.profiles.first(where: { $0.id == targetProfileID }) else { return }

        if prof.id == appState.activeProfile?.id {
            targetDatabases = appState.activeDatabases
            targetDatabase = appState.activeDatabases.first ?? ""
            targetTables = sourceTables
            if targetTable.isEmpty { targetTable = targetTables.first ?? "" }
            return
        }

        do {
            let conn = try await appState.openTransientConnection(for: prof)
            defer { Task { await conn.close() } }
            let dbs = (try? await conn.listDatabases()) ?? prof.effectiveDatabases
            targetDatabases = prof.kind.isFileBased ? ["main"] : (dbs.isEmpty ? prof.effectiveDatabases : dbs)
            targetDatabase = targetDatabases.first ?? ""
            let objs = try await conn.listObjects(database: targetDatabase.isEmpty ? nil : targetDatabase)
            targetTables = objs.filter { $0.kind == .table }.map(\.name).sorted()
            if !targetTables.contains(targetTable) {
                targetTable = targetTables.contains(sourceTable) ? sourceTable : (targetTables.first ?? "")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadTargetTables() async {
        guard let targetProfileID,
              let prof = appState.profiles.first(where: { $0.id == targetProfileID }) else { return }
        if prof.id == appState.activeProfile?.id {
            targetTables = (appState.objectsByDatabase[targetDatabase] ?? appState.objects)
                .filter { $0.kind == .table }.map(\.name).sorted()
            return
        }
        do {
            let conn = try await appState.openTransientConnection(for: prof)
            defer { Task { await conn.close() } }
            let objs = try await conn.listObjects(database: targetDatabase.isEmpty ? nil : targetDatabase)
            targetTables = objs.filter { $0.kind == .table }.map(\.name).sorted()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runDataDiff() async {
        guard let srcConn = appState.connection(for: sourceDatabase.isEmpty ? nil : sourceDatabase),
              let tgtProfID = targetProfileID,
              let tgtProf = appState.profiles.first(where: { $0.id == tgtProfID }) else { return }

        isComparing = true
        errorMessage = nil
        statusMessage = nil
        defer { isComparing = false }

        var transientConn: (any DatabaseConnection)?
        defer {
            if let transientConn {
                Task { await transientConn.close() }
            }
        }

        do {
            let tgtConn: any DatabaseConnection
            if tgtProf.id == appState.activeProfile?.id,
               let activeTgt = appState.connection(for: targetDatabase.isEmpty ? nil : targetDatabase) {
                tgtConn = activeTgt
            } else {
                let opened = try await appState.openTransientConnection(for: tgtProf)
                transientConn = opened
                tgtConn = opened
            }

            let srcRes = try await srcConn.fetchTableData(
                database: sourceDatabase.isEmpty ? nil : sourceDatabase,
                table: sourceTable,
                page: PageRequest(offset: 0, limit: maxRows),
                sort: nil,
                filter: nil
            )
            let tgtRes = try await tgtConn.fetchTableData(
                database: targetDatabase.isEmpty ? nil : targetDatabase,
                table: targetTable,
                page: PageRequest(offset: 0, limit: maxRows),
                sort: nil,
                filter: nil
            )

            let parsedKeys = keyColumnsText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let summary = DataDiffEngine.compare(source: srcRes, target: tgtRes, keyColumns: parsedKeys)
            diffSummary = summary
            regenerateSyncSQL()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func regenerateSyncSQL() {
        guard let diffSummary,
              let tgtProfID = targetProfileID,
              let tgtProf = appState.profiles.first(where: { $0.id == tgtProfID }) else { return }

        let dialect = DialectFactory.dialect(for: tgtProf.kind)
        let targetSchema = (tgtProf.kind == .mysql && !targetDatabase.isEmpty) ? targetDatabase : nil
        syncSQL = DataDiffEngine.buildSyncSQL(
            diff: diffSummary,
            targetTable: targetTable,
            targetSchema: targetSchema,
            dialect: dialect,
            includeDeletes: includeDeletes
        )
    }

    private func executeSyncOnTarget() async {
        guard let tgtProfID = targetProfileID,
              let tgtProf = appState.profiles.first(where: { $0.id == tgtProfID }) else { return }
        guard !tgtProf.isReadOnly else {
            errorMessage = appState.t("目标连接处于只读锁定状态，无法执行同步写入。", "Target connection is Read-Only locked.")
            return
        }

        let stmts = SQLStatementSplitter.split(syncSQL)
        guard !stmts.isEmpty else { return }

        isExecutingSync = true
        errorMessage = nil
        defer { isExecutingSync = false }

        var transientConn: (any DatabaseConnection)?
        defer {
            if let transientConn {
                Task { await transientConn.close() }
            }
        }

        do {
            let tgtConn: any DatabaseConnection
            if tgtProf.id == appState.activeProfile?.id,
               let activeTgt = appState.connection(for: targetDatabase.isEmpty ? nil : targetDatabase) {
                tgtConn = activeTgt
            } else {
                let opened = try await appState.openTransientConnection(for: tgtProf)
                transientConn = opened
                tgtConn = opened
            }
            let affected = try await tgtConn.executeBatch(statements: stmts, inTransaction: true)
            statusMessage = appState.t("已成功同步 \(stmts.count) 条语句（影响约 \(affected) 行）。", "Synced \(stmts.count) statement(s) (\(affected) affected).")
            await runDataDiff()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func statBadge(_ label: String, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2)
            Text("\(count)").font(.caption2.monospacedDigit().weight(.bold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.14))
        .foregroundStyle(color)
        .clipShape(Capsule())
    }

    private func statusPill(_ status: DataDiffRowStatus) -> some View {
        let (title, color): (String, Color) = {
            switch status {
            case .identical: return ("=", .secondary)
            case .modified: return (appState.t("差异", "MOD"), .orange)
            case .missingInTarget: return (appState.t("需插入", "+INS"), .green)
            case .addedInTarget: return (appState.t("多余", "-DEL"), .red)
            }
        }()
        return Text(title)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

enum DialectFactory {
    static func dialect(for kind: DatabaseKind) -> any SQLDialect {
        switch kind {
        case .sqlite: return SQLiteDialect()
        case .mysql, .clickhouse: return MySQLDialect()
        case .postgresql, .duckdb, .redis, .mongodb: return PostgresDialect()
        }
    }
}
