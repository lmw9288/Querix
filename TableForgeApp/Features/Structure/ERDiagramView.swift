import SwiftUI
import AppKit
import TableForgeCore

struct ERDiagramView: View {
    @Environment(AppState.self) private var appState
    let database: String?

    @State private var structures: [TableStructure] = []
    @State private var positions: [String: CGPoint] = [:]
    @State private var dragStartPositions: [String: CGPoint] = [:]
    @State private var selectedTableName: String?
    @State private var searchText: String = ""
    @State private var zoom: CGFloat = 1.0
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let cardWidth: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            if let errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(errorMessage).font(.callout)
                    Spacer()
                }
                .padding(10)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            if isLoading {
                Spacer()
                ProgressView(appState.t("正在构建 ER 图...", "Building ER diagram..."))
                Spacer()
            } else if visibleStructures.isEmpty {
                ContentUnavailableView(
                    structures.isEmpty ? appState.t("未找到数据表", "No Tables Found") : appState.t("没有匹配的数据表", "No Matching Tables"),
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text(structures.isEmpty
                                      ? appState.t("连接到包含数据表的数据库即可可视化外键关系。", "Connect to a database with tables to visualize foreign-key relationships.")
                                      : appState.t("清除搜索过滤条件以查看全部表。", "Clear the table filter to view all tables."))
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        relationshipCanvas
                        ForEach(visibleStructures, id: \.name) { table in
                            tableCard(table)
                                .position(positions[table.name] ?? CGPoint(x: 180, y: 180))
                                .gesture(dragGesture(for: table.name))
                                .onTapGesture {
                                    selectedTableName = (selectedTableName == table.name) ? nil : table.name
                                }
                        }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .scaleEffect(zoom, anchor: .topLeading)
                    .frame(width: canvasSize.width * zoom, height: canvasSize.height * zoom, alignment: .topLeading)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .onTapGesture {
                    selectedTableName = nil
                }
            }
        }
        .task(id: database) {
            await loadDiagram()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Label(appState.t("ER 关系图", "ER Diagram"), systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)

            Text(appState.t("\(visibleStructures.count) 张表 · \(totalFKCount) 条外键", "\(visibleStructures.count) tables · \(totalFKCount) FKs"))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(appState.t("筛选表名...", "Filter tables..."), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .frame(maxWidth: 190)

            Spacer()

            Button {
                copyMermaidER()
            } label: {
                Label(appState.t("复制 Mermaid", "Copy Mermaid"), systemImage: "doc.on.doc")
            }
            .disabled(visibleStructures.isEmpty)
            .help(appState.t("以 Mermaid Markdown 格式复制 ER 图", "Copy ER diagram as Mermaid markdown"))

            Button(appState.t("自动布局", "Auto Layout")) {
                resetLayout()
            }

            HStack(spacing: 4) {
                Button {
                    zoom = max(0.4, zoom - 0.1)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                Text("\(Int(zoom * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44)
                Button {
                    zoom = min(1.8, zoom + 0.1)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
            }

            Button {
                Task { await loadDiagram() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help(appState.t("重新加载表结构", "Reload Schema"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var visibleStructures: [TableStructure] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return structures }
        return structures.filter { $0.name.lowercased().contains(q) }
    }

    private var connectedNeighbors: Set<String> {
        guard let selected = selectedTableName else { return [] }
        var set: Set<String> = [selected]
        for t in structures {
            for fk in t.foreignKeys {
                if t.name == selected { set.insert(fk.toTable) }
                if fk.toTable == selected { set.insert(t.name) }
            }
        }
        return set
    }

    private var relationshipCanvas: some View {
        let visibleNames = Set(visibleStructures.map(\.name))
        return Canvas { context, _ in
            for table in visibleStructures {
                guard let fromCenter = positions[table.name] else { continue }
                for fk in table.foreignKeys {
                    guard visibleNames.contains(fk.toTable),
                          let toCenter = positions[fk.toTable] else { continue }

                    let isHighlighted = selectedTableName == nil || table.name == selectedTableName || fk.toTable == selectedTableName
                    let edgeColor = isHighlighted ? Color.accentColor : Color.secondary.opacity(0.25)

                    let startX = fromCenter.x + (toCenter.x >= fromCenter.x ? cardWidth / 2 : -cardWidth / 2)
                    let endX = toCenter.x + (toCenter.x >= fromCenter.x ? -cardWidth / 2 : cardWidth / 2)
                    let start = CGPoint(x: startX, y: fromCenter.y)
                    let end = CGPoint(x: endX, y: toCenter.y)

                    let dx = max(60, abs(end.x - start.x) * 0.45)
                    let c1 = CGPoint(x: start.x + (toCenter.x >= fromCenter.x ? dx : -dx), y: start.y)
                    let c2 = CGPoint(x: end.x + (toCenter.x >= fromCenter.x ? -dx : dx), y: end.y)

                    var path = Path()
                    path.move(to: start)
                    path.addCurve(to: end, control1: c1, control2: c2)

                    context.stroke(path, with: .color(edgeColor.opacity(isHighlighted ? 0.78 : 0.35)), lineWidth: isHighlighted ? 2.0 : 1.0)

                    let dotRect = CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: dotRect), with: .color(edgeColor))

                    if isHighlighted {
                        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 9)
                        let label = Text("\(fk.fromColumn) → \(fk.toColumn)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        context.draw(label, at: mid)
                    }
                }
            }
        }
    }

    private func tableCard(_ table: TableStructure) -> some View {
        let fkColumns = Set(table.foreignKeys.map(\.fromColumn))
        let isSelected = selectedTableName == table.name
        let isDimmed = selectedTableName != nil && !connectedNeighbors.contains(table.name)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "tablecells")
                    .font(.caption)
                    .foregroundStyle(.white)
                Text(table.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button {
                    appState.openTableData(table.name, database: database)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.9))
                }
                .buttonStyle(.borderless)
                .help(appState.t("打开数据表", "Open Table Data"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? Color.orange : Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                ForEach(table.columns.prefix(12)) { col in
                    HStack(spacing: 6) {
                        if col.isPrimaryKey {
                            Image(systemName: "key.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                        } else if fkColumns.contains(col.name) {
                            Image(systemName: "link")
                                .font(.system(size: 9))
                                .foregroundStyle(.blue)
                        } else {
                            Color.clear.frame(width: 9, height: 9)
                        }
                        Text(col.name)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if table.columns.count > 12 {
                    Text(appState.t("还有 \(table.columns.count - 12) 个列...", "+ \(table.columns.count - 12) more columns..."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(8)
        }
        .frame(width: cardWidth)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.orange : Color.secondary.opacity(0.28), lineWidth: isSelected ? 2 : 1)
        )
        .shadow(color: .black.opacity(isSelected ? 0.16 : 0.08), radius: isSelected ? 8 : 4, y: 2)
        .opacity(isDimmed ? 0.38 : 1.0)
    }

    private func dragGesture(for tableName: String) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStartPositions[tableName] == nil {
                    dragStartPositions[tableName] = positions[tableName] ?? CGPoint(x: 180, y: 180)
                }
                let origin = dragStartPositions[tableName] ?? .zero
                let invZoom = 1.0 / max(0.25, zoom)
                positions[tableName] = CGPoint(
                    x: max(140, origin.x + value.translation.width * invZoom),
                    y: max(100, origin.y + value.translation.height * invZoom)
                )
            }
            .onEnded { _ in
                dragStartPositions.removeValue(forKey: tableName)
            }
    }

    private var totalFKCount: Int {
        visibleStructures.reduce(0) { $0 + $1.foreignKeys.count }
    }

    private var canvasSize: CGSize {
        let maxX = positions.values.map(\.x).max() ?? 900
        let maxY = positions.values.map(\.y).max() ?? 600
        return CGSize(width: max(1000, maxX + 260), height: max(700, maxY + 240))
    }

    private func loadDiagram() async {
        guard let conn = appState.connection(for: database) else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let sourceObjects = database.flatMap { appState.objectsByDatabase[$0] } ?? appState.objects
        let tableObjects = Array(sourceObjects.filter { $0.kind == .table }.prefix(80))

        // Fast 2-query batch load across the entire database.
        let allCols = (try? await conn.listAllColumns(database: database)) ?? [:]
        let allFKs = (try? await conn.listAllForeignKeys(database: database)) ?? [:]

        var loaded: [TableStructure] = []
        loaded.reserveCapacity(tableObjects.count)
        for obj in tableObjects {
            if let cols = allCols[obj.name] ?? appState.cachedColumns(database: database, table: obj.name) {
                loaded.append(
                    TableStructure(
                        schema: database,
                        name: obj.name,
                        columns: cols,
                        indexes: [],
                        foreignKeys: allFKs[obj.name] ?? []
                    )
                )
            } else if let desc = try? await conn.describeTable(database: database, table: obj.name) {
                loaded.append(desc)
            }
        }

        structures = loaded
        if positions.isEmpty {
            resetLayout()
        } else {
            for (index, item) in loaded.enumerated() where positions[item.name] == nil {
                positions[item.name] = defaultPosition(forIndex: index, total: loaded.count)
            }
        }
    }

    private func resetLayout() {
        // Place tables with the most relationships first so connected hubs group cleanly near the top-left.
        var degree: [String: Int] = [:]
        for t in structures {
            degree[t.name, default: 0] += t.foreignKeys.count
            for fk in t.foreignKeys {
                degree[fk.toTable, default: 0] += 1
            }
        }
        let sorted = structures.sorted {
            let d0 = degree[$0.name, default: 0]
            let d1 = degree[$1.name, default: 0]
            return d0 != d1 ? d0 > d1 : $0.name < $1.name
        }
        var next: [String: CGPoint] = [:]
        for (idx, table) in sorted.enumerated() {
            next[table.name] = defaultPosition(forIndex: idx, total: sorted.count)
        }
        positions = next
    }

    private func defaultPosition(forIndex index: Int, total: Int) -> CGPoint {
        let columnsCount = total > 12 ? 4 : 3
        let col = index % columnsCount
        let row = index / columnsCount
        return CGPoint(
            x: 180 + CGFloat(col) * 320,
            y: 160 + CGFloat(row) * 290
        )
    }

    private func copyMermaidER() {
        var lines = ["erDiagram"]
        for t in visibleStructures {
            lines.append("    \(sanitizeMermaid(t.name)) {")
            for col in t.columns {
                let typeToken = sanitizeMermaid(col.declaredType.isEmpty ? "any" : col.declaredType)
                let pkTag = col.isPrimaryKey ? " PK" : ""
                lines.append("        \(typeToken) \(sanitizeMermaid(col.name))\(pkTag)")
            }
            lines.append("    }")
        }
        for t in visibleStructures {
            for fk in t.foreignKeys {
                lines.append("    \(sanitizeMermaid(fk.toTable)) ||--o{ \(sanitizeMermaid(t.name)) : \"\(fk.fromColumn)\"")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        appState.statusMessage = appState.t("已复制 Mermaid ER 图（\(visibleStructures.count) 张表）", "Copied Mermaid ER diagram (\(visibleStructures.count) tables)")
    }

    private func sanitizeMermaid(_ raw: String) -> String {
        raw.replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "(", with: "_")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: ",", with: "_")
    }
}
