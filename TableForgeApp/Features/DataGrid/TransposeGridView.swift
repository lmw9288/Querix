import SwiftUI
import AppKit
import TableForgeCore

/// Record/Transpose view rendering rows as vertical columns and columns as rows — ideal for wide tables (50+ columns).
struct TransposeGridView: View {
    let result: QueryResult
    let language: AppLanguage
    var onQuickLook: ((_ rowIndex: Int, _ column: ColumnMetadata, _ value: CellValue) -> Void)?

    @State private var rowStartOffset: Int = 0
    @State private var columnFilter: String = ""
    private let columnsPerPage = 6

    private var visibleColumns: [(offset: Int, meta: ColumnMetadata)] {
        let q = columnFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return result.columns.enumerated().compactMap { idx, col in
            if !q.isEmpty && !col.name.lowercased().contains(q) && !col.declaredType.lowercased().contains(q) {
                return nil
            }
            return (idx, col)
        }
    }

    private var displayedRowIndices: [Int] {
        guard !result.rows.isEmpty else { return [] }
        let safeStart = min(max(0, rowStartOffset), result.rows.count - 1)
        let safeEnd = min(result.rows.count, safeStart + columnsPerPage)
        return Array(safeStart..<safeEnd)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down.square")
                    .foregroundStyle(Color.accentColor)
                Text(language.t("行列转置视图（宽表模式）", "Transposed Record View"))
                    .font(.caption.weight(.semibold))

                TextField(language.t("筛选列名...", "Filter columns..."), text: $columnFilter)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 180)

                Spacer()

                if !result.rows.isEmpty {
                    let first = (displayedRowIndices.first ?? 0) + 1
                    let last = (displayedRowIndices.last ?? 0) + 1
                    Text(language.t("第 \(first)–\(last) 行 / 共 \(result.rows.count) 行", "Rows \(first)–\(last) of \(result.rows.count)"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Button {
                        rowStartOffset = max(0, rowStartOffset - columnsPerPage)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .controlSize(.small)
                    .disabled(rowStartOffset <= 0)

                    Button {
                        if rowStartOffset + columnsPerPage < result.rows.count {
                            rowStartOffset += columnsPerPage
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .controlSize(.small)
                    .disabled(rowStartOffset + columnsPerPage >= result.rows.count)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if result.rows.isEmpty {
                ContentUnavailableView(
                    language.t("暂无行数据", "No Rows"),
                    systemImage: "tray"
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Header Row
                        HStack(spacing: 0) {
                            Text(language.t("字段名", "Column"))
                                .font(.caption.weight(.bold))
                                .frame(width: 190, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            Divider()
                            Text(language.t("类型", "Type"))
                                .font(.caption.weight(.bold))
                                .frame(width: 110, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                            ForEach(displayedRowIndices, id: \.self) { rowIdx in
                                Divider()
                                Text("Row #\(rowIdx + 1)")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .frame(width: 210, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                        }
                        .background(Color(nsColor: .controlBackgroundColor))
                        Divider()

                        ForEach(visibleColumns, id: \.offset) { colPair in
                            HStack(spacing: 0) {
                                HStack(spacing: 4) {
                                    if colPair.meta.isPrimaryKey {
                                        Image(systemName: "key.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.orange)
                                    }
                                    Text(colPair.meta.name)
                                        .font(.system(.caption, design: .monospaced, weight: .medium))
                                        .lineLimit(1)
                                }
                                .frame(width: 190, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)

                                Divider()

                                Text(colPair.meta.declaredType.isEmpty ? "ANY" : colPair.meta.declaredType)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 110, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)

                                ForEach(displayedRowIndices, id: \.self) { rowIdx in
                                    let cell: CellValue = (colPair.offset < result.rows[rowIdx].count)
                                        ? result.rows[rowIdx][colPair.offset]
                                        : .null
                                    Divider()
                                    Text(cell.displayText)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(cell.isNull ? .tertiary : .primary)
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                        .frame(width: 210, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                        .onTapGesture(count: 2) {
                                            onQuickLook?(rowIdx, colPair.meta, cell)
                                        }
                                }
                            }
                            .background(colPair.offset % 2 == 0 ? Color.clear : Color.secondary.opacity(0.035))
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
