import SwiftUI
import TableForgeCore

struct VisualQueryBuilderSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    struct JoinClause: Identifiable {
        let id = UUID()
        var joinType: String = "LEFT JOIN"
        var rightTable: String
        var leftCol: String
        var rightCol: String
    }

    struct SelectedColItem: Identifiable {
        var id: String { "\(table).\(column)" }
        let table: String
        let column: String
        var aggregate: String = "NONE" // NONE, COUNT, SUM, AVG, MIN, MAX
    }

    @State private var selectedDatabase: String = ""
    @State private var primaryTable: String = ""
    @State private var joins: [JoinClause] = []
    @State private var selectedColumns: [SelectedColItem] = []
    @State private var whereFilter: String = ""
    @State private var orderByCol: String = ""
    @State private var orderDesc: Bool = true
    @State private var limitCount: Int = 100

    @State private var tableColumns: [String: [ColumnMetadata]] = [:]
    @State private var allForeignKeys: [String: [ForeignKeyMetadata]] = [:]
    @State private var isLoading = false

    private var availableTables: [String] {
        let objs = appState.objectsByDatabase[selectedDatabase] ?? appState.objects
        return objs.filter { $0.kind == .table || $0.kind == .view }.map(\.name).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(appState.t("可视化 SQL 查询生成器", "Visual Query Builder"), systemImage: "rectangle.connected.to.line.below")
                    .font(.headline)
                Spacer()
                if appState.activeDatabases.count > 1 {
                    Picker("", selection: $selectedDatabase) {
                        ForEach(appState.activeDatabases, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .frame(maxWidth: 160)
                }
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            HStack(alignment: .top, spacing: 14) {
                // Left: Primary Table + JOINs + Columns picker
                VStack(alignment: .leading, spacing: 10) {
                    Picker(appState.t("主表 (FROM)", "Primary Table"), selection: $primaryTable) {
                        ForEach(availableTables, id: \.self) { tbl in
                            Text(tbl).tag(tbl)
                        }
                    }
                    .onChange(of: primaryTable) { _, newTbl in
                        autoSuggestJoinsAndColumns(for: newTbl)
                    }

                    HStack {
                        Text(appState.t("关联表 (JOINs)", "Joined Tables"))
                            .font(.caption.bold())
                        Spacer()
                        Menu {
                            ForEach(availableTables.filter { $0 != primaryTable }, id: \.self) { candidate in
                                Button(candidate) {
                                    addJoinTable(candidate)
                                }
                            }
                        } label: {
                            Label(appState.t("添加 JOIN", "Add JOIN"), systemImage: "plus")
                                .font(.caption)
                        }
                    }

                    ForEach($joins) { $j in
                        let leftCols = tableColumns[primaryTable]?.map(\.name) ?? ["id"]
                        let rightCols = tableColumns[j.rightTable]?.map(\.name) ?? ["id"]
                        HStack(spacing: 6) {
                            Picker("", selection: $j.joinType) {
                                Text("LEFT JOIN").tag("LEFT JOIN")
                                Text("INNER JOIN").tag("INNER JOIN")
                                Text("RIGHT JOIN").tag("RIGHT JOIN")
                            }
                            .frame(width: 105)
                            Text(j.rightTable).font(.system(.caption, design: .monospaced, weight: .semibold))
                            Text("ON")
                            Picker("", selection: $j.leftCol) {
                                ForEach(leftCols, id: \.self) { Text("\(primaryTable).\($0)").tag($0) }
                            }
                            .frame(width: 110)
                            Text("=")
                            Picker("", selection: $j.rightCol) {
                                ForEach(rightCols, id: \.self) { Text("\(j.rightTable).\($0)").tag($0) }
                            }
                            .frame(width: 110)
                            Button {
                                joins.removeAll { $0.id == j.id }
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                        .font(.caption2)
                    }

                    Divider()

                    Text(appState.t("选择输出列与聚合", "Select Columns & Aggregates"))
                        .font(.caption.bold())

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            let involved = [primaryTable] + joins.map(\.rightTable)
                            ForEach(involved, id: \.self) { tbl in
                                if !tbl.isEmpty {
                                    Text(tbl)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                        .padding(.top, 4)
                                    ForEach(tableColumns[tbl] ?? [], id: \.name) { col in
                                        let isSel = selectedColumns.contains(where: { $0.table == tbl && $0.column == col.name })
                                        HStack {
                                            Toggle(col.name, isOn: Binding(
                                                get: { isSel },
                                                set: { on in
                                                    if on {
                                                        selectedColumns.append(SelectedColItem(table: tbl, column: col.name))
                                                    } else {
                                                        selectedColumns.removeAll { $0.table == tbl && $0.column == col.name }
                                                    }
                                                }
                                            ))
                                            .font(.system(.caption, design: .monospaced))
                                            Spacer()
                                            if let idx = selectedColumns.firstIndex(where: { $0.table == tbl && $0.column == col.name }) {
                                                Picker("", selection: $selectedColumns[idx].aggregate) {
                                                    Text("Raw").tag("NONE")
                                                    Text("COUNT").tag("COUNT")
                                                    Text("SUM").tag("SUM")
                                                    Text("AVG").tag("AVG")
                                                    Text("MIN").tag("MIN")
                                                    Text("MAX").tag("MAX")
                                                }
                                                .labelsHidden()
                                                .frame(width: 90)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .frame(minWidth: 420)

                // Right: Conditions + Live SQL Preview
                VStack(alignment: .leading, spacing: 10) {
                    Text(appState.t("WHERE 过滤条件（可选）", "WHERE Condition (Optional)"))
                        .font(.caption.bold())
                    TextField("e.g. status = 'active' AND created_at >= '2026-01-01'", text: $whereFilter)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))

                    HStack {
                        TextField(appState.t("ORDER BY 列", "ORDER BY column"), text: $orderByCol)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        Toggle("DESC", isOn: $orderDesc)
                            .toggleStyle(.button)
                            .controlSize(.small)
                        Stepper("LIMIT \(limitCount)", value: $limitCount, in: 10...10_000, step: 50)
                            .font(.caption)
                    }

                    Text(appState.t("实时生成的 SQL", "Generated SQL Preview"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    ScrollView {
                        Text(generatedSQL)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    HStack {
                        Spacer()
                        Button(appState.t("在 SQL 控制台打开", "Open in SQL Console")) {
                            appState.openNewSQLConsole(database: selectedDatabase, initialTitle: "Visual Query", initialSQL: generatedSQL)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(primaryTable.isEmpty)
                    }
                }
                .frame(minWidth: 320)
            }
        }
        .padding(16)
        .frame(width: 820, height: 540)
        .onAppear {
            selectedDatabase = appState.activeDatabases.first ?? "main"
        }
        .task(id: selectedDatabase) {
            await loadMetadata()
        }
    }

    private var generatedSQL: String {
        guard !primaryTable.isEmpty, let conn = appState.connection(for: selectedDatabase) else {
            return "-- Select a table to build a SQL query"
        }
        let d = conn.dialect
        let schema: String? = (appState.activeProfile?.kind == .mysql) ? selectedDatabase : nil

        let hasAggregates = selectedColumns.contains { $0.aggregate != "NONE" }
        var groupCols: [String] = []
        let selectExprs: [String]
        if selectedColumns.isEmpty {
            selectExprs = ["\(d.quoteIdentifier(primaryTable)).*"]
        } else {
            selectExprs = selectedColumns.map { item in
                let colRef = "\(d.quoteIdentifier(item.table)).\(d.quoteIdentifier(item.column))"
                if item.aggregate == "NONE" {
                    if hasAggregates { groupCols.append(colRef) }
                    return colRef
                }
                return "\(item.aggregate)(\(colRef)) AS \(d.quoteIdentifier("\(item.aggregate.lowercased())_\(item.column)"))"
            }
        }

        var lines: [String] = []
        lines.append("SELECT \(selectExprs.joined(separator: ",\n       "))")
        lines.append("FROM \(d.qualifiedTableName(table: primaryTable, schema: schema))")
        for j in joins {
            let rightQ = d.qualifiedTableName(table: j.rightTable, schema: schema)
            lines.append("\(j.joinType) \(rightQ) ON \(d.quoteIdentifier(primaryTable)).\(d.quoteIdentifier(j.leftCol)) = \(d.quoteIdentifier(j.rightTable)).\(d.quoteIdentifier(j.rightCol))")
        }
        let trimmedWhere = whereFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWhere.isEmpty {
            lines.append("WHERE \(trimmedWhere)")
        }
        if hasAggregates && !groupCols.isEmpty {
            lines.append("GROUP BY \(groupCols.joined(separator: ", "))")
        }
        let trimmedOrder = orderByCol.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOrder.isEmpty {
            lines.append("ORDER BY \(trimmedOrder) \(orderDesc ? "DESC" : "ASC")")
        }
        lines.append("LIMIT \(limitCount);")
        return lines.joined(separator: "\n")
    }

    private func loadMetadata() async {
        guard let conn = appState.connection(for: selectedDatabase) else { return }
        isLoading = true
        defer { isLoading = false }
        tableColumns = (try? await conn.listAllColumns(database: selectedDatabase)) ?? appState.cachedColumnsByTable
        allForeignKeys = (try? await conn.listAllForeignKeys(database: selectedDatabase)) ?? [:]
        if primaryTable.isEmpty, let first = availableTables.first {
            primaryTable = first
            autoSuggestJoinsAndColumns(for: first)
        }
    }

    private func autoSuggestJoinsAndColumns(for tbl: String) {
        joins = []
        selectedColumns = (tableColumns[tbl] ?? []).prefix(5).map { SelectedColItem(table: tbl, column: $0.name) }
    }

    private func addJoinTable(_ rightTable: String) {
        if let fk = allForeignKeys[primaryTable]?.first(where: { $0.toTable == rightTable }) {
            joins.append(JoinClause(rightTable: rightTable, leftCol: fk.fromColumn, rightCol: fk.toColumn))
            return
        }
        if let fkRev = allForeignKeys[rightTable]?.first(where: { $0.toTable == primaryTable }) {
            joins.append(JoinClause(rightTable: rightTable, leftCol: fkRev.toColumn, rightCol: fkRev.fromColumn))
            return
        }
        joins.append(JoinClause(rightTable: rightTable, leftCol: "id", rightCol: "\(primaryTable)_id"))
    }
}
