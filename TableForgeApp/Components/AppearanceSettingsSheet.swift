import SwiftUI

struct AppearanceSettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(appState.t("外观与排版设置", "Appearance & Typography"), systemImage: "paintbrush")
                    .font(.headline)
                Spacer()
                Button(appState.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            Form {
                Section(appState.t("主题与语言", "Theme & Language")) {
                    Picker(appState.t("界面外观", "Theme Mode"), selection: Binding(
                        get: { appState.themeMode },
                        set: { appState.setThemeMode($0) }
                    )) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Text(mode.title(for: appState.language)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker(appState.t("界面语言", "Interface Language"), selection: Binding(
                        get: { appState.language },
                        set: { appState.setLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(appState.t("数据网格与 SQL 编辑器", "Data Grid & SQL Editor")) {
                    Picker(appState.t("表格行高密度", "Grid Row Density"), selection: Binding(
                        get: { appState.gridDensity },
                        set: { appState.setGridDensity($0) }
                    )) {
                        ForEach(GridRowDensity.allCases) { density in
                            Text(density.title(for: appState.language)).tag(density)
                        }
                    }

                    HStack {
                        Text(appState.t("表格字号：\(Int(appState.gridFontSize)) pt", "Grid Font Size: \(Int(appState.gridFontSize)) pt"))
                        Slider(
                            value: Binding(
                                get: { appState.gridFontSize },
                                set: { appState.setGridFontSize($0) }
                            ),
                            in: 10...18,
                            step: 1
                        )
                    }

                    HStack {
                        Text(appState.t("SQL 编辑器字号：\(Int(appState.editorFontSize)) pt", "SQL Editor Font Size: \(Int(appState.editorFontSize)) pt"))
                        Slider(
                            value: Binding(
                                get: { appState.editorFontSize },
                                set: { appState.setEditorFontSize($0) }
                            ),
                            in: 10...22,
                            step: 1
                        )
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding()
        .frame(width: 480, height: 370)
    }
}
