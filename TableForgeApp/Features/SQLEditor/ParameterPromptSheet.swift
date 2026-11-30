import SwiftUI
import TableForgeCore

struct ParameterPromptSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let statements: [String]
    let parameters: [SQLParameterDescriptor]
    let initialValues: [String: String]
    let dialect: (any SQLDialect)?
    let onRun: ([String: String], [String]) -> Void

    @State private var values: [String: String] = [:]
    @State private var quoteStrings: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(Color.accentColor)
                Text(appState.t("填写查询参数", "Bind Query Parameters"))
                    .font(.headline)
                Spacer()
                Text(appState.t("\(parameters.count) 个参数", "\(parameters.count) parameter(s)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(parameters) { param in
                        HStack(spacing: 10) {
                            Text(param.rawToken)
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.14))
                                .foregroundStyle(.orange)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .frame(width: 130, alignment: .leading)

                            TextField(
                                appState.t("输入值（支持 NULL、数字、字符串）", "Value (NULL, number, or string)"),
                                text: Binding(
                                    get: { values[param.rawToken] ?? "" },
                                    set: { values[param.rawToken] = $0 }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                        }
                    }

                    Toggle(appState.t("自动为文本参数加引号与转义（NULL / 纯数字不加）", "Auto-quote & escape text values (NULL & numbers stay unquoted)"), isOn: $quoteStrings)
                        .font(.caption)
                        .padding(.top, 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(appState.t("绑定后 SQL 预览", "Bound SQL Preview"))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Text(boundStatements.joined(separator: ";\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Button(appState.t("取消", "Cancel"), role: .cancel) {
                    dismiss()
                }
                Spacer()
                Button(appState.t("执行查询", "Execute")) {
                    let bound = boundStatements
                    onRun(values, bound)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(18)
        .frame(width: 540)
        .onAppear {
            var initMap: [String: String] = [:]
            for p in parameters {
                initMap[p.rawToken] = initialValues[p.rawToken] ?? initialValues[p.name] ?? ""
            }
            values = initMap
        }
    }

    private var boundStatements: [String] {
        statements.map {
            SQLParameterEngine.bind(sql: $0, values: values, quoteStrings: quoteStrings, dialect: dialect)
        }
    }
}
