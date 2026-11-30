import SwiftUI
import TableForgeCore

struct SchemaLinterSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDatabase: String = ""
    @State private var findings: [SchemaLintFinding] = []
    @State private var isScanning = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(appState.t("Schema 健康体检与索引建议 (Linter)", "Schema Health Linter & Index Advisor"), systemImage: "checklist.checked")
                    .font(.headline)
                Spacer()
                if appState.activeDatabases.count > 1 {
                    Picker("", selection: $selectedDatabase) {
                        ForEach(appState.activeDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .frame(maxWidth: 180)
                }
                Button(appState.t("重新扫描", "Rescan")) {
                    Task { await runScan() }
                }
                .disabled(isScanning)

                let allFixSQL = findings.compactMap(\.suggestedFixSQL).joined(separator: "\n")
                if !allFixSQL.isEmpty {
                    Button(appState.t("导出全部修复 SQL", "Open All Fixes")) {
                        appState.openNewSQLConsole(database: selectedDatabase, initialTitle: "Schema Lint Fixes", initialSQL: allFixSQL)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }

            if isScanning {
                Spacer()
                HStack {
                    Spacer()
                    ProgressView(appState.t("正在扫描全部表的主键、外键索引与冗余索引...", "Scanning PKs, FK indexes, and redundant indexes..."))
                    Spacer()
                }
                Spacer()
            } else if findings.isEmpty {
                ContentUnavailableView(
                    appState.t("未发现明显 Schema 规范问题", "No Schema Issues Detected"),
                    systemImage: "checkmark.seal.fill",
                    description: Text(appState.t("当前库表均符合主键、外键索引及索引去重最佳实践。", "All scanned tables satisfy PK, FK index, and redundancy checks."))
                )
            } else {
                List(findings) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            severityBadge(item.severity)
                            Text(item.tableName)
                                .font(.system(.callout, design: .monospaced, weight: .semibold))
                            Text("• \(item.title)")
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text(item.ruleCode)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let fixSQL = item.suggestedFixSQL {
                            HStack(spacing: 8) {
                                Text(fixSQL)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))

                                Button(appState.t("在控制台打开", "Open SQL")) {
                                    appState.openNewSQLConsole(database: selectedDatabase, initialTitle: "Fix \(item.tableName)", initialSQL: fixSQL)
                                    dismiss()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: 760, height: 520)
        .onAppear {
            selectedDatabase = appState.activeDatabases.first ?? "main"
        }
        .task(id: selectedDatabase) {
            if !selectedDatabase.isEmpty {
                await runScan()
            }
        }
    }

    @ViewBuilder
    private func severityBadge(_ sev: SchemaLintSeverity) -> some View {
        let color: Color = {
            switch sev {
            case .critical: return .red
            case .warning: return .orange
            case .info: return .blue
            }
        }()
        Text(sev.rawValue.uppercased())
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func runScan() async {
        guard let conn = appState.connection(for: selectedDatabase),
              let profile = appState.activeProfile else { return }
        isScanning = true
        errorMessage = nil
        defer { isScanning = false }

        let objs = (appState.objectsByDatabase[selectedDatabase] ?? appState.objects).filter { $0.kind == .table }
        var structures: [TableStructure] = []
        for obj in objs.prefix(100) {
            if let st = try? await conn.describeTable(database: selectedDatabase, table: obj.name) {
                structures.append(st)
            }
        }
        let metaMap = Dictionary(uniqueKeysWithValues: appState.tableMetadata(for: selectedDatabase).map { ($0.name, $0) })
        findings = SchemaLinterEngine.analyze(
            structures: structures,
            metadataByName: metaMap,
            dialect: conn.dialect,
            kind: profile.kind,
            schema: (profile.kind == .mysql) ? selectedDatabase : nil
        )
    }
}
