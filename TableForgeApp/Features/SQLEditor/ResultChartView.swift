import SwiftUI
import Charts
import TableForgeCore

struct ResultChartView: View {
    @Environment(AppState.self) private var appState
    let result: QueryResult
    var compact: Bool = false

    enum ChartKind: String, CaseIterable, Identifiable {
        case bar
        case line
        case area
        case pie
        var id: String { rawValue }
    }

    struct DataPoint: Identifiable {
        let id = UUID()
        let label: String
        let value: Double
    }

    @State private var chartKind: ChartKind = .bar
    @State private var labelColumn: String = ""
    @State private var valueColumn: String = ""

    private var numericColumns: [ColumnMetadata] {
        result.columns.filter { col in
            guard let colIdx = result.columns.firstIndex(where: { $0.name == col.name }) else { return false }
            return result.rows.prefix(30).contains { row in
                colIdx < row.count && numericValue(of: row[colIdx]) != nil
            }
        }
    }

    private var points: [DataPoint] {
        guard let labelIdx = result.columns.firstIndex(where: { $0.name == labelColumn }),
              let valIdx = result.columns.firstIndex(where: { $0.name == valueColumn }) else {
            return []
        }
        return result.rows.prefix(60).enumerated().compactMap { idx, row in
            guard valIdx < row.count, let num = numericValue(of: row[valIdx]) else { return nil }
            let rawLabel = labelIdx < row.count ? row[labelIdx].displayText : "#\(idx + 1)"
            let label = rawLabel.isEmpty ? "#\(idx + 1)" : String(rawLabel.prefix(24))
            return DataPoint(label: label, value: num)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("", selection: $chartKind) {
                    Text(appState.t("柱状", "Bar")).tag(ChartKind.bar)
                    Text(appState.t("折线", "Line")).tag(ChartKind.line)
                    Text(appState.t("面积", "Area")).tag(ChartKind.area)
                    Text(appState.t("饼图", "Pie")).tag(ChartKind.pie)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: compact ? 180 : 220)

                if !result.columns.isEmpty {
                    Picker(appState.t("维度", "X"), selection: $labelColumn) {
                        ForEach(result.columns) { col in
                            Text(col.name).tag(col.name)
                        }
                    }
                    .frame(maxWidth: 130)
                }

                if !numericColumns.isEmpty {
                    Picker(appState.t("数值", "Y"), selection: $valueColumn) {
                        ForEach(numericColumns) { col in
                            Text(col.name).tag(col.name)
                        }
                    }
                    .frame(maxWidth: 130)
                }

                Spacer()
            }
            .controlSize(.small)

            if numericColumns.isEmpty || points.isEmpty {
                ContentUnavailableView(
                    appState.t("无法生成图表", "Chart Unavailable"),
                    systemImage: "chart.bar.xaxis",
                    description: Text(appState.t("需要至少包含一列数值列的结果集才能绘图。", "Query result must include at least one numeric column."))
                )
                .frame(minHeight: compact ? 140 : 200)
            } else {
                Chart(points) { pt in
                    switch chartKind {
                    case .bar:
                        BarMark(
                            x: .value(labelColumn, pt.label),
                            y: .value(valueColumn, pt.value)
                        )
                        .foregroundStyle(Color.accentColor.gradient)
                    case .line:
                        LineMark(
                            x: .value(labelColumn, pt.label),
                            y: .value(valueColumn, pt.value)
                        )
                        .interpolationMethod(.catmullRom)
                        PointMark(
                            x: .value(labelColumn, pt.label),
                            y: .value(valueColumn, pt.value)
                        )
                    case .area:
                        AreaMark(
                            x: .value(labelColumn, pt.label),
                            y: .value(valueColumn, pt.value)
                        )
                        .foregroundStyle(Color.accentColor.opacity(0.25))
                        LineMark(
                            x: .value(labelColumn, pt.label),
                            y: .value(valueColumn, pt.value)
                        )
                    case .pie:
                        SectorMark(
                            angle: .value(valueColumn, max(0, pt.value)),
                            innerRadius: .ratio(0.45),
                            angularInset: 1.5
                        )
                        .foregroundStyle(by: .value(labelColumn, pt.label))
                    }
                }
                .frame(minHeight: compact ? 160 : 240, maxHeight: compact ? 220 : 320)
                .padding(.top, 4)
            }
        }
        .padding(compact ? 8 : 12)
        .onAppear {
            syncDefaultColumns()
        }
        .onChange(of: result.id) { _, _ in
            syncDefaultColumns()
        }
    }

    private func syncDefaultColumns() {
        if labelColumn.isEmpty || !result.columns.contains(where: { $0.name == labelColumn }) {
            let nonNum = result.columns.first { col in
                !numericColumns.contains(where: { $0.name == col.name })
            }
            labelColumn = nonNum?.name ?? result.columns.first?.name ?? ""
        }
        if valueColumn.isEmpty || !numericColumns.contains(where: { $0.name == valueColumn }) {
            valueColumn = numericColumns.last?.name ?? ""
        }
    }

    private func numericValue(of cell: CellValue) -> Double? {
        switch cell {
        case .integer(let v): return Double(v)
        case .real(let v) where v.isFinite: return v
        case .text(let s):
            if let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
                return d
            }
            return nil
        default:
            return nil
        }
    }
}
