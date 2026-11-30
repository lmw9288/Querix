import SwiftUI
import TableForgeCore

struct ResultDiffSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    struct CandidateResult: Identifiable, Hashable {
        let id: UUID
        let title: String
        let result: QueryResult
    }

    let candidates: [CandidateResult]

    @State private var baselineID: UUID?
    @State private var targetID: UUID?
    @State private var showOnlyChanges: Bool = true

    private var summary: ResultDiffSummary? {
        guard let b = candidates.first(where: { $0.id == baselineID })?.result,
              let t = candidates.first(where: { $0.id == targetID })?.result else {
            return nil
        }
        return ResultDiffEngine.compare(baseline: b, target: t)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(appState.t("查询结果对比 (Diff)", "Result Set Diff"), systemImage: "square.split.2x1")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            HStack(spacing: 12) {
                Picker(appState.t("基准结果", "Baseline"), selection: $baselineID) {
                    ForEach(candidates) { c in
                        Text("\(c.title) (\(c.result.rows.count) rows)").tag(Optional(c.id))
                    }
                }
                .frame(maxWidth: 280)

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                Picker(appState.t("对比结果", "Target"), selection: $targetID) {
                    ForEach(candidates) { c in
                        Text("\(c.title) (\(c.result.rows.count) rows)").tag(Optional(c.id))
                    }
                }
                .frame(maxWidth: 280)

                Spacer()

                Toggle(appState.t("仅显示差异行", "Changes Only"), isOn: $showOnlyChanges)
                    .toggleStyle(.checkbox)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if let summary {
                HStack(spacing: 12) {
                    badge(appState.t("新增 \(summary.addedCount)", "+\(summary.addedCount) Added"), color: .green)
                    badge(appState.t("修改 \(summary.modifiedCount)", "~\(summary.modifiedCount) Modified"), color: .orange)
                    badge(appState.t("删除 \(summary.removedCount)", "-\(summary.removedCount) Removed"), color: .red)
                    badge(appState.t("未变 \(summary.unchangedCount)", "=\(summary.unchangedCount) Same"), color: .secondary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)

                Divider()

                let visibleDiffs = showOnlyChanges ? summary.diffs.filter { $0.status != .unchanged } : summary.diffs
                if visibleDiffs.isEmpty {
                    ContentUnavailableView(
                        appState.t("两个结果集完全一致", "Result Sets Are Identical"),
                        systemImage: "checkmark.seal.fill"
                    )
                } else {
                    List(visibleDiffs) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text(statusLabel(row.status))
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(statusColor(row.status).opacity(0.16))
                                    .foregroundStyle(statusColor(row.status))
                                    .clipShape(Capsule())

                                Text("Key: \(row.rowKey)")
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))

                                if !row.changedColumns.isEmpty {
                                    Text(appState.t("变更列：\(row.changedColumns.joined(separator: ", "))", "Changed: \(row.changedColumns.joined(separator: ", "))"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }

                            switch row.status {
                            case .added:
                                Text(formatRow(row.targetRow, columns: summary.columns))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.green)
                            case .removed:
                                Text(formatRow(row.baselineRow, columns: summary.columns))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.red)
                            case .modified:
                                Text("- " + formatRow(row.baselineRow, columns: summary.columns))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.red)
                                Text("+ " + formatRow(row.targetRow, columns: summary.columns))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.green)
                            case .unchanged:
                                Text(formatRow(row.targetRow, columns: summary.columns))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .listStyle(.inset)
                }
            } else {
                ContentUnavailableView(
                    appState.t("至少需要两个查询结果才能对比", "Need Two Results to Compare"),
                    systemImage: "square.split.2x1",
                    description: Text(appState.t("可以先固定一轮查询结果（Pin），修改 SQL 后再运行即可进行 Diff。", "Pin a query result first, run another query, then compare."))
                )
            }
        }
        .frame(width: 820, height: 540)
        .onAppear {
            if baselineID == nil { baselineID = candidates.first?.id }
            if targetID == nil { targetID = candidates.count > 1 ? candidates[1].id : candidates.first?.id }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func statusLabel(_ status: ResultRowDiff.Status) -> String {
        switch status {
        case .added: return appState.t("新增", "ADDED")
        case .removed: return appState.t("删除", "REMOVED")
        case .modified: return appState.t("变更", "MODIFIED")
        case .unchanged: return appState.t("未变", "SAME")
        }
    }

    private func statusColor(_ status: ResultRowDiff.Status) -> Color {
        switch status {
        case .added: return .green
        case .removed: return .red
        case .modified: return .orange
        case .unchanged: return .secondary
        }
    }

    private func formatRow(_ row: [CellValue]?, columns: [String]) -> String {
        guard let row else { return "" }
        return zip(columns, row).map { "\($0.0)=\($0.1.displayText)" }.joined(separator: " | ")
    }
}
