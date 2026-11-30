import SwiftUI
import AppKit
import TableForgeCore

struct ObjectDefinitionSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let target: ObjectDefinitionTarget

    @State private var definitionText: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(target.object.kind.rawValue.uppercased()): \(target.object.name)")
                        .font(.headline)
                    if let detail = target.object.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()

                if target.object.kind == .trigger && appState.activeProfile?.kind == .postgresql && !appState.isReadOnlyEffective {
                    let isDisabled = target.object.detail?.contains("DISABLED") == true
                    Button(isDisabled ? appState.t("启用触发器", "Enable Trigger") : appState.t("禁用触发器", "Disable Trigger")) {
                        Task { await toggleTrigger(enable: isDisabled) }
                    }
                    .buttonStyle(.bordered)
                }

                Button(appState.t("在 SQL 控制台打开", "Open in SQL Console")) {
                    appState.openNewSQLConsole(database: target.database, initialTitle: target.object.name, initialSQL: definitionText)
                    dismiss()
                }

                Button(appState.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(definitionText, forType: .string)
                    appState.statusMessage = appState.t("已复制定义源码", "Copied definition")
                }

                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            if isLoading {
                Spacer()
                HStack {
                    Spacer()
                    ProgressView(appState.t("正在读取对象定义...", "Loading object definition..."))
                    Spacer()
                }
                Spacer()
            } else {
                ScrollView {
                    Text(definitionText.isEmpty ? "-- (No definition)" : definitionText)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(width: 680, height: 480)
        .task {
            await loadDefinition()
        }
    }

    private func loadDefinition() async {
        isLoading = true
        defer { isLoading = false }
        guard let conn = appState.connection(for: target.database) else {
            errorMessage = appState.t("无活动连接。", "No active connection.")
            return
        }
        do {
            definitionText = try await conn.fetchObjectDefinition(database: target.database, object: target.object)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleTrigger(enable: Bool) async {
        guard let conn = appState.connection(for: target.database) else { return }
        do {
            let tableHint = target.object.detail?.split(separator: " ").first.map(String.init)
            try await conn.setTriggerEnabled(
                database: target.database,
                triggerName: target.object.name,
                tableName: tableHint,
                enabled: enable
            )
            await appState.refreshSchema()
            await loadDefinition()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
