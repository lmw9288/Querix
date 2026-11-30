import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TableForgeCore

struct ConnectionTransferSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var importText: String = ""
    @State private var feedbackMessage: String?
    @State private var isError: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(appState.t("批量导入 / 导出连接配置", "Import / Export Connections"), systemImage: "arrow.up.arrow.down.circle")
                    .font(.headline)
                Spacer()
                Button(appState.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(appState.t("导出已保存连接（不含明文密码）", "Export Saved Connections (Passwords Stripped)"))
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 10) {
                    Button {
                        exportBundleFile()
                    } label: {
                        Label(appState.t("导出 JSON 配置包...", "Export JSON Bundle..."), systemImage: "square.and.arrow.up")
                    }
                    .disabled(appState.profiles.isEmpty)

                    Button {
                        copyBundleJSON()
                    } label: {
                        Label(appState.t("复制 JSON 到剪贴板", "Copy Bundle JSON"), systemImage: "doc.on.doc")
                    }
                    .disabled(appState.profiles.isEmpty)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(appState.t("导入连接（支持 TableForge JSON 或多行连接 URI）", "Import Connections (TableForge JSON or Connection URIs)"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(appState.t("从文件读取...", "From File...")) {
                        importFromFile()
                    }
                    .controlSize(.small)
                }

                TextEditor(text: $importText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 160)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                HStack {
                    Spacer()
                    Button(appState.t("解析并导入连接", "Parse & Import")) {
                        Task { await runImport(data: Data(importText.utf8)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.caption)
                    .foregroundStyle(isError ? .red : .green)
            }
        }
        .padding()
        .frame(width: 600, height: 470)
    }

    private func exportBundleFile() {
        do {
            let data = try ConnectionBundleCodec.encodeBundle(profiles: appState.profiles)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "tableforge-connections.json"
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
                isError = false
                feedbackMessage = appState.t("已导出 \(appState.profiles.count) 个连接配置。", "Exported \(appState.profiles.count) connection(s).")
            }
        } catch {
            isError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func copyBundleJSON() {
        do {
            let data = try ConnectionBundleCodec.encodeBundle(profiles: appState.profiles)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
            isError = false
            feedbackMessage = appState.t("已复制 \(appState.profiles.count) 个连接到剪贴板。", "Copied \(appState.profiles.count) connection(s).")
        } catch {
            isError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json, .plainText]
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url) {
            importText = String(decoding: data, as: UTF8.self)
            Task { await runImport(data: data) }
        }
    }

    private func runImport(data: Data) async {
        do {
            let imported = try ConnectionBundleCodec.decodeProfiles(from: data)
            for p in imported {
                await appState.saveProfile(p, password: nil)
            }
            isError = false
            feedbackMessage = appState.t("成功导入 \(imported.count) 个连接配置。", "Successfully imported \(imported.count) connection(s).")
        } catch {
            isError = true
            feedbackMessage = error.localizedDescription
        }
    }
}
