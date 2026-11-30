import SwiftUI
import TableForgeCore

struct MockDataGeneratorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let database: String?
    let tableName: String

    @State private var structure: TableStructure?
    @State private var strategies: [String: MockColumnStrategy] = [:]
    @State private var rowCount: Int = 50
    @State private var fkSamples: [String: [CellValue]] = [:]
    @State private var previewRows: [[CellValue]] = []
    @State private var previewCols: [ColumnMetadata] = []
    @State private var isLoading = true
    @State private var isGenerating = false
    @State private var errorMessage: String?

    private enum SimpleStrategyKind: String, CaseIterable, Identifiable {
        case auto = "Auto"
        case skip = "Skip"
        case uuid = "UUID"
        case fullName = "Full Name"
        case email = "Email"
        case phone = "Phone"
        case url = "URL"
        case intRange = "Integer (1..10000)"
        case decimalRange = "Decimal (1..999)"
        case boolean = "Boolean"
        case recentDate = "Recent Date/Time"
        case jsonObject = "JSON Object"
        case enumStatus = "Status List"
        case fkSample = "FK Lookup Sample"
        case fixed = "Fixed Text"

        var id: String { rawValue }

        static func from(_ s: MockColumnStrategy) -> SimpleStrategyKind {
            switch s {
            case .auto: return .auto
            case .skip: return .skip
            case .uuid: return .uuid
            case .fullName: return .fullName
            case .email: return .email
            case .phone: return .phone
            case .url: return .url
            case .integerRange: return .intRange
            case .decimalRange: return .decimalRange
            case .boolean: return .boolean
            case .recentDate: return .recentDate
            case .jsonObject: return .jsonObject
            case .enumValues: return .enumStatus
            case .foreignKeySample: return .fkSample
            case .fixed: return .fixed
            }
        }

        func toStrategy(fixedValue: String = "sample") -> MockColumnStrategy {
            switch self {
            case .auto: return .auto
            case .skip: return .skip
            case .uuid: return .uuid
            case .fullName: return .fullName
            case .email: return .email
            case .phone: return .phone
            case .url: return .url
            case .intRange: return .integerRange(min: 1, max: 10_000)
            case .decimalRange: return .decimalRange(min: 1.0, max: 999.99)
            case .boolean: return .boolean
            case .recentDate: return .recentDate
            case .jsonObject: return .jsonObject
            case .enumStatus: return .enumValues(["active", "pending", "completed", "archived"])
            case .fkSample: return .foreignKeySample
            case .fixed: return .fixed(fixedValue)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(appState.t("生成 Mock 测试数据 — \(tableName)", "Mock Data Generator — \(tableName)"), systemImage: "wand.and.stars")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            if isLoading {
                Spacer()
                ProgressView(appState.t("正在分析表结构与外键...", "Analyzing table schema & foreign keys..."))
                Spacer()
            } else if let structure {
                VStack(alignment: .leading, spacing: 12) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 12) {
                        Text(appState.t("生成行数：", "Rows to Generate:"))
                            .font(.callout.weight(.medium))
                        Picker("", selection: $rowCount) {
                            Text("10").tag(10)
                            Text("50").tag(50)
                            Text("200").tag(200)
                            Text("1000").tag(1000)
                            Text("5000").tag(5000)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 320)

                        Spacer()

                        Button(appState.t("刷新预览", "Refresh Preview")) {
                            regeneratePreview(structure: structure)
                        }
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(structure.columns) { col in
                                let currentKind = SimpleStrategyKind.from(strategies[col.name] ?? .auto)
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(col.name)
                                            .font(.system(.callout, design: .monospaced, weight: .medium))
                                        Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 210, alignment: .leading)

                                    Picker("", selection: Binding(
                                        get: { currentKind },
                                        set: { newKind in
                                            strategies[col.name] = newKind.toStrategy()
                                            regeneratePreview(structure: structure)
                                        }
                                    )) {
                                        ForEach(SimpleStrategyKind.allCases) { k in
                                            Text(k.rawValue).tag(k)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 190)

                                    if let sampleIdx = previewCols.firstIndex(where: { $0.name == col.name }),
                                       let firstRow = previewRows.first,
                                       sampleIdx < firstRow.count {
                                        Text("e.g. \(firstRow[sampleIdx].displayText)")
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    } else if currentKind == .skip {
                                        Text(appState.t("（交由数据库默认/自增）", "(DB auto / default)"))
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(10)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxHeight: 280)

                    HStack {
                        if let env = appState.activeProfile?.environment, env == .production {
                            Label(appState.t("当前处于 PROD 生产环境，请确认后再插入！", "PRODUCTION environment active — insert with care!"), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Spacer()
                        Button {
                            Task { await executeInsert(structure: structure) }
                        } label: {
                            if isGenerating {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(appState.t("插入 \(rowCount) 条模拟数据", "Insert \(rowCount) Mock Rows"))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isGenerating || appState.isReadOnlyEffective || previewCols.isEmpty)
                    }
                }
                .padding()
            }
        }
        .frame(width: 680, height: 520)
        .task {
            await loadStructureAndSamples()
        }
    }

    private func loadStructureAndSamples() async {
        isLoading = true
        defer { isLoading = false }
        guard let conn = appState.connection(for: database) else { return }
        do {
            let st = try await conn.describeTable(database: database, table: tableName)
            var initialStrats: [String: MockColumnStrategy] = [:]
            for col in st.columns {
                initialStrats[col.name] = MockDataGenerator.inferStrategy(for: col, foreignKeys: st.foreignKeys)
            }

            var loadedFKs: [String: [CellValue]] = [:]
            for fk in st.foreignKeys {
                let tblQ = conn.dialect.qualifiedTableName(table: fk.toTable, schema: (appState.activeProfile?.kind == .mysql) ? database : nil)
                let colQ = conn.dialect.quoteIdentifier(fk.toColumn)
                let sql = "SELECT \(colQ) FROM \(tblQ) LIMIT 100;"
                if let res = try? await conn.execute(sql: sql) {
                    let vals = res.rows.compactMap(\.first).filter { !$0.isNull }
                    if !vals.isEmpty {
                        loadedFKs[fk.fromColumn] = vals
                    }
                }
            }

            structure = st
            strategies = initialStrats
            fkSamples = loadedFKs
            regeneratePreview(structure: st)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func regeneratePreview(structure: TableStructure) {
        let preview = MockDataGenerator.generateRows(
            structure: structure,
            strategies: strategies,
            count: min(3, rowCount),
            fkSamples: fkSamples
        )
        previewCols = preview.columns
        previewRows = preview.rows
    }

    private func executeInsert(structure: TableStructure) async {
        guard let conn = appState.connection(for: database) else { return }
        isGenerating = true
        defer { isGenerating = false }

        let schema: String? = (appState.activeProfile?.kind == .mysql) ? database : nil
        let statements = MockDataGenerator.generateInsertStatements(
            table: tableName,
            schema: schema,
            structure: structure,
            strategies: strategies,
            count: rowCount,
            fkSamples: fkSamples,
            dialect: conn.dialect
        )
        guard !statements.isEmpty else { return }

        do {
            if appState.activeProfile?.kind == .mysql, let database, !database.isEmpty {
                _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(database));")
            }
            _ = try await conn.executeBatch(statements: statements, inTransaction: true)
            await appState.recordWriteAudit(
                database: database,
                sql: "-- MockDataGenerator inserted \(rowCount) rows into \(tableName)\n\(statements.first ?? "")",
                affectedRows: rowCount,
                succeeded: true,
                errorMessage: nil
            )
            appState.statusMessage = appState.t("已向 \(tableName) 插入 \(rowCount) 条模拟数据", "Inserted \(rowCount) mock rows into \(tableName)")
            await appState.refreshTableMetadata(for: database)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
