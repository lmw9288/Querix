import SwiftUI
import TableForgeCore

struct SavedQueriesPopover: View {
    @Environment(AppState.self) private var appState

    let currentSQL: String
    let activeDatabase: String?
    let onInsert: (String) -> Void
    let onRun: (String) -> Void

    @State private var queryName: String = ""
    @State private var folderName: String = ""
    @State private var searchText: String = ""

    private var filteredQueries: [SavedQuery] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = appState.savedQueries
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(q)
                || ($0.folder?.lowercased().contains(q) ?? false)
                || $0.sql.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(appState.t("收藏常用 SQL 查询", "Saved Queries"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    TextField(appState.t("给当前 SQL 命名...", "Name current SQL..."), text: $queryName)
                        .textFieldStyle(.roundedBorder)
                    TextField(appState.t("分组（可选）", "Folder"), text: $folderName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                    Button(appState.t("收藏", "Save")) {
                        let name = queryName
                        let folder = folderName
                        queryName = ""
                        folderName = ""
                        Task {
                            await appState.saveQuery(name: name, sql: currentSQL, database: activeDatabase, folder: folder)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(queryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || currentSQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Divider()

            TextField(appState.t("搜索已收藏 SQL...", "Search saved queries..."), text: $searchText)
                .textFieldStyle(.roundedBorder)

            if filteredQueries.isEmpty {
                ContentUnavailableView(
                    appState.t("暂无收藏的 SQL", "No Saved Queries"),
                    systemImage: "star",
                    description: Text(appState.t("在上方输入名称即可永久保存常用 SQL 脚本。", "Save reusable queries above for one-click access."))
                )
                .frame(height: 220)
            } else {
                List(filteredQueries) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                            Text(item.name)
                                .font(.callout.weight(.semibold))
                            if let folder = item.folder {
                                Text(folder)
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            Button(appState.t("填入", "Load")) {
                                onInsert(item.sql)
                            }
                            .controlSize(.mini)
                            Button(appState.t("执行", "Run")) {
                                onRun(item.sql)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            Button {
                                Task { await appState.deleteSavedQuery(item.id) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                        Text(item.sql)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
                .frame(height: 250)
            }
        }
        .padding(12)
        .frame(width: 480)
    }
}
