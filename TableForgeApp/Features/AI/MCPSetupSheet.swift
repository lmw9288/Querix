import SwiftUI
import AppKit

struct MCPSetupSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var copied = false

    private var executablePath: String {
        let installed = "/Applications/TableForge.app/Contents/MacOS/TableForge"
        if FileManager.default.isExecutableFile(atPath: installed) {
            return installed
        }
        return Bundle.main.executablePath ?? installed
    }

    private var configJSON: String {
        """
        {
          "mcpServers": {
            "tableforge": {
              "command": "\(executablePath)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(appState.t("TableForge 本地只读 MCP Server", "TableForge Local Read-Only MCP Server"), systemImage: "cpu.fill")
                    .font(.headline)
                Spacer()
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Text(appState.t(
                "可将 TableForge 直接作为标准 stdio MCP Server 接入 Antigravity、Claude Code、Cursor 等 AI 客户端。所有暴露的查询均强制开启只读会话锁、行上限截断（200 行）以及本地脱敏规则，且复用加密 Vault 凭证。",
                "Expose TableForge as a standard stdio MCP Server to Antigravity, Claude Code, or Cursor. Enforces read-only session locks, 200-row limits, and column masking using your encrypted Vault credentials."
            ))
            .font(.callout)
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text(appState.t("已暴露的工具（Read-Only Tools）", "Exposed Tools"))
                    .font(.caption.bold())
                HStack(spacing: 8) {
                    ForEach(["list_connections", "list_tables", "describe_table", "run_readonly_query"], id: \.self) { tool in
                        Text(tool)
                            .font(.system(.caption2, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(appState.t("MCP 客户端配置 JSON（可直接粘贴使用）", "MCP Client Configuration JSON"))
                        .font(.caption.bold())
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(configJSON, forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? appState.t("已复制", "Copied") : appState.t("复制 JSON", "Copy JSON"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Text(configJSON)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(18)
        .frame(width: 600, height: 390)
    }
}
