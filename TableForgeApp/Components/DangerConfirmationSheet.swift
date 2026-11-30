import SwiftUI

struct DangerConfirmationSheet: View {
    @Environment(AppState.self) private var appState
    let prompt: PendingDangerPrompt
    let onCancel: () -> Void

    @State private var typedConfirmName: String = ""

    private var canExecute: Bool {
        guard let expected = prompt.expectedConfirmName, !expected.isEmpty else {
            return true
        }
        return typedConfirmName.trimmingCharacters(in: .whitespacesAndNewlines) == expected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(prompt.expectedConfirmName != nil
                         ? appState.t("生产环境 (PROD) 高危操作确认", "PRODUCTION Destructive Operation Guard")
                         : appState.t("确认执行高风险 SQL", "Confirm Dangerous SQL"))
                        .font(.headline)
                    Text(prompt.warning)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ScrollView {
                Text(prompt.statements.joined(separator: ";\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: 170)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if let expected = prompt.expectedConfirmName, !expected.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(appState.t("当前为 PROD 生产环境，请输入连接名称 `\(expected)` 以解锁执行：", "This connection is PRODUCTION. Type connection name `\(expected)` to unlock:"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    TextField(expected, text: $typedConfirmName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                }
                .padding(10)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button(appState.t("取消", "Cancel"), role: .cancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(appState.t("仍然执行", "Execute Anyway"), role: .destructive) {
                    let action = prompt.onConfirm
                    appState.dangerPrompt = nil
                    action()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!canExecute)
            }
        }
        .padding(18)
        .frame(width: 540)
    }
}
