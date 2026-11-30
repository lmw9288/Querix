import SwiftUI
import AppKit
import TableForgeCore

struct SchemaDiffSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var sourceDB: String = ""
    @State private var targetDB: String = ""
    @State private var report: SchemaDiffReport?
    @State private var isComparing: Bool = false
    @State private var isApplying: Bool = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("库表结构对比 (Schema Diff)", "Schema Diff & Migration SQL"), systemImage: "arrow.left.arrow.right")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            HStack(spacing: 12) {
                Picker(appState.t("基准库", "Source"), selection: $sourceDB) {
                    ForEach(appState.activeDatabases, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                .frame(maxWidth: 200)

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                Picker(appState.t("目标库", "Target"), selection: $targetDB) {
                    ForEach(appState.activeDatabases, id: \.self) { db in
                        Text(db).tag(db)
                    }
                }
                .frame(maxWidth: 200)

                Button {
                    Task { await runCompare() }
                } label: {
                    if isComparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(appState.t("开始对比", "Compare"), systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isComparing || appState.activeDatabases.count < 2 || sourceDB == targetDB)

                Spacer()

                if let report, !report.migrationScript.isEmpty {
                    Button(appState.t("复制迁移 SQL", "Copy Migration SQL")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.migrationScript, forType: .string)
                    }
                    Button(appState.t("在控制台打开", "Open in Console")) {
                        appState.openNewSQLConsole(
                            database: targetDB,
                            initialTitle: "Migration \(sourceDB)->\(targetDB)",
                            initialSQL: report.migrationScript
                        )
                        dismiss()
                    }
                }
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if appState.activeDatabases.count < 2 {
                ContentUnavailableView(
                    appState.t("需要挂载至少两个数据库进行对比", "Mount at Least 2 Databases"),
                    systemImage: "externaldrive.connected.to.line.below",
                    description: Text(appState.t("在左侧栏顶部菜单挂载另一个库后，即可对比两库表结构差异并生成迁移 DDL。", "Mount another database in the sidebar to compare schemas and generate migration SQL."))
                )
            } else if let report {
                if report.isIdentical {
                    ContentUnavailableView(
                        appState.t("两个数据库结构完全一致", "Schemas Are Identical"),
                        systemImage: "checkmark.seal.fill"
                    )
                } else {
                    HSplitView {
                        List(report.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(kindBadge(item.kind))
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(kindColor(item.kind).opacity(0.16))
                                        .foregroundStyle(kindColor(item.kind))
                                        .clipShape(Capsule())
                                    Text(item.tableName)
                                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                                }
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        .frame(minWidth: 320)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(appState.t("生成的迁移 SQL（作用于目标库 \(targetDB)）", "Generated Migration SQL (for \(targetDB))"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding([.top, .horizontal], 10)

                            ScrollView {
                                Text(report.migrationScript.isEmpty ? appState.t("-- 当前差异需手动评估（如类型变更或额外表）", "-- Review mismatches manually") : report.migrationScript)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                            }
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                    }
                }
            } else {
                ContentUnavailableView(
                    appState.t("选择基准库与目标库并点击对比", "Select Source & Target Databases"),
                    systemImage: "arrow.left.arrow.right"
                )
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(8)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .padding(8)
            }
        }
        .frame(width: 860, height: 540)
        .onAppear {
            sourceDB = appState.activeDatabases.first ?? ""
            targetDB = appState.activeDatabases.dropFirst().first ?? sourceDB
        }
    }

    private func runCompare() async {
        guard let srcConn = appState.connection(for: sourceDB),
              let dstConn = appState.connection(for: targetDB),
              let kind = appState.activeProfile?.kind else {
            return
        }
        isComparing = true
        errorMessage = nil
        statusMessage = nil
        defer { isComparing = false }

        do {
            let srcObjs = (try await srcConn.listObjects(database: sourceDB)).filter { $0.kind == .table }
            let dstObjs = (try await dstConn.listObjects(database: targetDB)).filter { $0.kind == .table }

            var srcStructs: [TableStructure] = []
            for obj in srcObjs.prefix(80) {
                if let desc = try? await srcConn.describeTable(database: sourceDB, table: obj.name) {
                    srcStructs.append(desc)
                }
            }
            var dstStructs: [TableStructure] = []
            for obj in dstObjs.prefix(80) {
                if let desc = try? await dstConn.describeTable(database: targetDB, table: obj.name) {
                    dstStructs.append(desc)
                }
            }

            let targetSchema = (kind == .mysql) ? targetDB : nil
            report = SchemaDiffEngine.compare(
                source: srcStructs,
                target: dstStructs,
                targetSchema: targetSchema,
                targetDialect: dstConn.dialect,
                targetKind: kind
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func kindBadge(_ kind: TableSchemaDiffItem.Kind) -> String {
        switch kind {
        case .missingTableInTarget: return appState.t("缺表", "NEW TABLE")
        case .extraTableInTarget: return appState.t("多余表", "EXTRA TABLE")
        case .missingColumnInTarget: return appState.t("缺列", "NEW COL")
        case .columnTypeMismatch: return appState.t("类型差异", "MISMATCH")
        case .missingIndexInTarget: return appState.t("缺索引", "NEW INDEX")
        case .missingForeignKeyInTarget: return appState.t("缺外键", "NEW FK")
        }
    }

    private func kindColor(_ kind: TableSchemaDiffItem.Kind) -> Color {
        switch kind {
        case .missingTableInTarget, .missingColumnInTarget, .missingIndexInTarget, .missingForeignKeyInTarget:
            return .blue
        case .columnTypeMismatch:
            return .orange
        case .extraTableInTarget:
            return .red
        }
    }
}
