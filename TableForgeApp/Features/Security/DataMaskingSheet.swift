import SwiftUI
import AppKit
import TableForgeCore

struct DataMaskingSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var rules: [DataMaskingRule] = []
    @State private var isEnabled: Bool = true
    @State private var newPattern: String = ""
    @State private var newStrategy: MaskingStrategy = .partial

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(appState.t("敏感字段本地脱敏规则", "Sensitive Column Masking Rules"), systemImage: "eye.slash")
                    .font(.headline)
                Spacer()
                Toggle(appState.t("启用全局脱敏浏览", "Enable Masking"), isOn: $isEnabled)
            }

            Text(appState.t("支持通配符 *（例如 *phone*、*email*、*token*）。开启后在数据网格与结果集预览时自动打码，避免投屏或截图泄密。", "Supports wildcard * (e.g. *phone*, *email*, *token*). Masks matching columns when browsing read-only grids."))
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            HStack(spacing: 8) {
                TextField(appState.t("列名通配符，如 *card_no*", "Column wildcard, e.g. *card_no*"), text: $newPattern)
                    .textFieldStyle(.roundedBorder)
                Picker("", selection: $newStrategy) {
                    Text(appState.t("部分打码 (a***@x.com)", "Partial")).tag(MaskingStrategy.partial)
                    Text(appState.t("完全隐藏 (••••••••)", "Redact")).tag(MaskingStrategy.redact)
                    Text(appState.t("指纹哈希 (#A1B2C3D4)", "Hash")).tag(MaskingStrategy.hash)
                }
                .frame(width: 190)
                Button(appState.t("添加", "Add")) {
                    let pat = newPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !pat.isEmpty else { return }
                    rules.insert(DataMaskingRule(columnPattern: pat, strategy: newStrategy), at: 0)
                    newPattern = ""
                }
                .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            List {
                ForEach($rules) { $rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $rule.isEnabled)
                            .labelsHidden()
                        TextField("Pattern", text: $rule.columnPattern)
                            .textFieldStyle(.plain)
                            .font(.system(.callout, design: .monospaced))
                        Spacer()
                        Picker("", selection: $rule.strategy) {
                            Text("Partial").tag(MaskingStrategy.partial)
                            Text("Redact").tag(MaskingStrategy.redact)
                            Text("Hash").tag(MaskingStrategy.hash)
                        }
                        .labelsHidden()
                        .frame(width: 110)

                        Button(role: .destructive) {
                            let id = rule.id
                            rules.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 240)

            HStack {
                Button(appState.t("恢复默认规则", "Reset Defaults")) {
                    rules = DataMaskingEngine.defaultRules
                }
                Spacer()
                Button(appState.t("取消", "Cancel"), role: .cancel) { dismiss() }
                Button(appState.t("保存", "Save")) {
                    appState.setMaskingEnabled(isEnabled)
                    Task {
                        await appState.saveMaskingRules(rules)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 600, height: 460)
        .onAppear {
            rules = appState.maskingRules
            isEnabled = appState.isMaskingEnabled
        }
    }
}

struct AuditLogSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var onlyProd: Bool = false

    var body: some View {
        let filtered = appState.auditEntries.filter { entry in
            if onlyProd && entry.environment != .production { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return true }
            return entry.sql.lowercased().contains(q)
                || entry.connectionName.lowercased().contains(q)
                || (entry.database?.lowercased().contains(q) ?? false)
        }

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(appState.t("写操作审计流水 (Write Audit Log)", "Write Operation Audit Log"), systemImage: "list.bullet.clipboard")
                    .font(.headline)
                Spacer()
                Button(appState.t("导出 JSON", "Export JSON")) {
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    enc.dateEncodingStrategy = .iso8601
                    if let data = try? enc.encode(filtered) {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "tableforge_audit_log.json"
                        if panel.runModal() == .OK, let url = panel.url {
                            try? data.write(to: url)
                        }
                    }
                }
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack {
                TextField(appState.t("搜索连接、库名或 SQL...", "Filter by connection, database, or SQL..."), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Toggle("PROD Only", isOn: $onlyProd)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .tint(.red)
            }

            Divider()

            if filtered.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text(appState.t("暂无匹配的写操作审计记录。", "No matching write audit entries."))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                List(filtered) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            EnvironmentBadge(environment: entry.environment)
                            Text(entry.connectionName)
                                .font(.caption.weight(.semibold))
                            if let db = entry.database {
                                Text("[\(db)]")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.succeeded ? .green : .red)
                                .font(.caption)
                            if let aff = entry.affectedRows {
                                Text("\(aff) rows")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(entry.timestamp, style: .date)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(entry.timestamp, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.sql)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(3)
                        if let err = entry.errorMessage, !err.isEmpty {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: 720, height: 500)
        .task {
            await appState.refreshAuditLog()
        }
    }
}
