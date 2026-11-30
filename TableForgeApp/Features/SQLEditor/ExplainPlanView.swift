import SwiftUI
import TableForgeCore

struct ExplainPlanView: View {
    @Environment(AppState.self) private var appState
    let summary: ExplainPlanSummary
    var onAskAIAgent: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Label(appState.t("可视化执行计划", "Visual Execution Plan"), systemImage: "gauge.with.dots.needle.33percent")
                    .font(.subheadline.weight(.semibold))

                if let exec = summary.executionTimeMs {
                    Text(appState.t("执行耗时：\(String(format: "%.2f ms", exec))", "Execution: \(String(format: "%.2f ms", exec))"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let plan = summary.planningTimeMs {
                    Text(appState.t("规划耗时：\(String(format: "%.2f ms", plan))", "Planning: \(String(format: "%.2f ms", plan))"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if summary.hasFullTableScan {
                    Label(appState.t("发现全表扫描", "Full Table Scan Detected"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }

                Spacer()

                if let onAskAIAgent {
                    Button {
                        onAskAIAgent()
                    } label: {
                        Label(appState.t("AI 诊断优化", "Ask AI to Optimize"), systemImage: "sparkles")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(summary.roots) { root in
                        ExplainNodeRow(node: root, depth: 0, maxMetric: summary.maxCostOrTime)
                    }
                }
                .padding(12)
            }
        }
    }
}

private struct ExplainNodeRow: View {
    @Environment(AppState.self) private var appState
    let node: ExplainPlanNode
    let depth: Int
    let maxMetric: Double

    var body: some View {
        let metric = node.actualTimeMs ?? node.totalCost ?? node.estimatedRows ?? 0
        let fraction = maxMetric > 0 ? min(1.0, max(0.04, metric / maxMetric)) : 0

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(node.operation)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(node.isFullScan ? .orange : .primary)

                if let target = node.target {
                    Text(target)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.12))
                        .foregroundStyle(.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                if node.isFullScan {
                    Text(appState.t("全表扫描", "FULL SCAN"))
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }

                Spacer()

                HStack(spacing: 10) {
                    if let est = node.estimatedRows {
                        Text(appState.t("预计行: \(Int(est))", "Est Rows: \(Int(est))"))
                    }
                    if let actual = node.actualRows {
                        Text(appState.t("实际行: \(Int(actual))", "Actual: \(Int(actual))"))
                    }
                    if let cost = node.totalCost {
                        Text(String(format: "Cost: %.1f", cost))
                    }
                    if let ms = node.actualTimeMs {
                        Text(String(format: "%.2f ms", ms))
                            .fontWeight(.semibold)
                    }
                }
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            if let detail = node.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if metric > 0 {
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 2)
                        .fill((node.isFullScan ? Color.orange : Color.accentColor).opacity(0.2))
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(node.isFullScan ? Color.orange : Color.accentColor)
                                .frame(width: geo.size.width * fraction)
                        }
                }
                .frame(height: 5)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(node.isFullScan ? Color.orange.opacity(0.45) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
        .padding(.leading, CGFloat(depth) * 18)

        ForEach(node.children) { child in
            ExplainNodeRow(node: child, depth: depth + 1, maxMetric: maxMetric)
        }
    }
}
