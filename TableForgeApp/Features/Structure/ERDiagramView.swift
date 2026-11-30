import SwiftUI
import TableForgeCore

struct ERDiagramView: View {
    @Environment(AppState.self) private var appState
    let database: String?

    @State private var structures: [TableStructure] = []
    @State private var positions: [String: CGPoint] = [:]
    @State private var dragStartPositions: [String: CGPoint] = [:]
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
                ProgressView("Building ER diagram...")
                Spacer()
            } else if structures.isEmpty {
                ContentUnavailableView(
                    "No Tables Found",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("Connect to a database with tables to visualize foreign-key relationships.")
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        relationshipCanvas
                        ForEach(structures, id: \.name) { table in
                            tableCard(table)
                                .position(positions[table.name] ?? CGPoint(x: 180, y: 180))
                                .gesture(dragGesture(for: table.name))
                        }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .scaleEffect(zoom, anchor: .topLeading)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
        .task {
            await loadDiagram()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Label("ER Relationship Diagram", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)

            Text("\(structures.count) table(s), \(totalFKCount) relationship(s)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button("Reset Layout") {
                resetLayout()
            }

            HStack(spacing: 4) {
                Button {
                    zoom = max(0.5, zoom - 0.1)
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
            .help("Reload Schema")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var relationshipCanvas: some View {
        Canvas { context, _ in
            for table in structures {
                guard let fromCenter = positions[table.name] else { continue }
                for fk in table.foreignKeys {
                    guard let toCenter = positions[fk.toTable] else { continue }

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

                    context.stroke(path, with: .color(.accentColor.opacity(0.65)), lineWidth: 1.75)

                    // Draw small target dot
                    let dotRect = CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: dotRect), with: .color(.accentColor))

                    // Draw edge label at midpoint
                    let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 8)
                    let label = Text("\(fk.fromColumn) → \(fk.toColumn)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    context.draw(label, at: mid)
                }
            }
        }
    }

    private func tableCard(_ table: TableStructure) -> some View {
        let fkColumns = Set(table.foreignKeys.map(\.fromColumn))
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
                .help("Open Table Data")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                ForEach(table.columns.prefix(14)) { col in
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
                if table.columns.count > 14 {
                    Text("+ \(table.columns.count - 14) more columns...")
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
                .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }

    private func dragGesture(for tableName: String) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStartPositions[tableName] == nil {
                    dragStartPositions[tableName] = positions[tableName] ?? CGPoint(x: 180, y: 180)
                }
                let origin = dragStartPositions[tableName] ?? .zero
                positions[tableName] = CGPoint(
                    x: max(140, origin.x + value.translation.width),
                    y: max(100, origin.y + value.translation.height)
                )
            }
            .onEnded { _ in
                dragStartPositions.removeValue(forKey: tableName)
            }
    }

    private var totalFKCount: Int {
        structures.reduce(0) { $0 + $1.foreignKeys.count }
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

        do {
            let sourceObjects = database.flatMap { appState.objectsByDatabase[$0] } ?? appState.objects
            let tableObjects = sourceObjects.filter { $0.kind == .table }
            var loaded: [TableStructure] = []
            for obj in tableObjects.prefix(30) {
                if let desc = try? await conn.describeTable(database: database, table: obj.name) {
                    loaded.append(desc)
                }
            }
            structures = loaded
            if positions.isEmpty {
                resetLayout()
            } else {
                for (index, item) in loaded.enumerated() where positions[item.name] == nil {
                    positions[item.name] = defaultPosition(forIndex: index)
                }
            }
        }
    }

    private func resetLayout() {
        var next: [String: CGPoint] = [:]
        for (idx, table) in structures.enumerated() {
            next[table.name] = defaultPosition(forIndex: idx)
        }
        positions = next
    }

    private func defaultPosition(forIndex index: Int) -> CGPoint {
        let columnsCount = 3
        let col = index % columnsCount
        let row = index / columnsCount
        return CGPoint(
            x: 180 + CGFloat(col) * 320,
            y: 160 + CGFloat(row) * 280
        )
    }
}
