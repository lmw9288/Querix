import SwiftUI
import TableForgeCore

struct SemanticGlossarySheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var term: String = ""
    @State private var definition: String = ""
    @State private var sqlHint: String = ""
    @State private var scopeToCurrentConnection: Bool = true

    private var relevantEntries: [SemanticGlossaryEntry] {
        let activeID = appState.activeProfile?.id
        return appState.semanticGlossary.filter { $0.connectionID == nil || $0.connectionID == activeID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label(appState.t("业务语义词典与 AI Few-Shot 上下文", "Semantic Glossary & Few-Shot Context"), systemImage: "text.book.closed")
                        .font(.headline)
                    Text(appState.t(
                        "已收录 \(relevantEntries.count) 条业务口径，外加 \(appState.savedQueries.count) 条收藏 SQL 自动作为 Few-Shot 示例召回。",
                        "\(relevantEntries.count) glossary term(s) + \(appState.savedQueries.count) saved SQL query(ies) recalled dynamically for AI."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
            }
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField(appState.t("业务术语（如：卡住的订单）", "Business term (e.g. Stuck Orders)"), text: $term)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 210)
                    TextField(appState.t("口径说明（如：pending 超过 10 分钟未更新）", "Business definition"), text: $definition)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 8) {
                    TextField(appState.t("SQL 条件/表达式提示（如：status IN ('pending') AND updated_at < NOW() - INTERVAL 10 MINUTE）", "SQL snippet hint (optional)"), text: $sqlHint)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))

                    if appState.activeProfile != nil {
                        Toggle(appState.t("仅限当前连接", "Current Conn Only"), isOn: $scopeToCurrentConnection)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                    }

                    Button {
                        addEntry()
                    } label: {
                        Label(appState.t("添加", "Add"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))

            Divider()

            if relevantEntries.isEmpty {
                Spacer()
                ContentUnavailableView(
                    appState.t("暂无业务语义词条", "No Glossary Entries Yet"),
                    systemImage: "book.closed",
                    description: Text(appState.t("定义业务别名或状态枚举含义后，Schema AI 与 Agent 生成复杂 SQL 一次命中率将显著提升。", "Define domain terms & metric formulas so AI generates accurate SQL on the first try."))
                )
                Spacer()
            } else {
                List(relevantEntries) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.term)
                                    .font(.subheadline.weight(.semibold))
                                Text(entry.connectionID == nil ? appState.t("全局", "Global") : (appState.activeProfile?.name ?? "Conn"))
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            }
                            Text(entry.definition)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            if !entry.sqlHint.isEmpty {
                                Text(entry.sqlHint)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(nsColor: .controlBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                        }
                        Spacer()
                        Button(role: .destructive) {
                            deleteEntry(entry.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 720, height: 500)
    }

    private func addEntry() {
        let entry = SemanticGlossaryEntry(
            connectionID: (scopeToCurrentConnection ? appState.activeProfile?.id : nil),
            term: term.trimmingCharacters(in: .whitespacesAndNewlines),
            definition: definition.trimmingCharacters(in: .whitespacesAndNewlines),
            sqlHint: sqlHint.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        var updated = appState.semanticGlossary
        updated.insert(entry, at: 0)
        Task { await appState.saveSemanticGlossary(updated) }
        term = ""
        definition = ""
        sqlHint = ""
    }

    private func deleteEntry(_ id: UUID) {
        var updated = appState.semanticGlossary
        updated.removeAll { $0.id == id }
        Task { await appState.saveSemanticGlossary(updated) }
    }
}
