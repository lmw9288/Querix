import SwiftUI

struct AppearanceSettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(appState.t("外观、查询安全与 AI 隐私设置", "Appearance, Query Safety & AI Privacy"), systemImage: "paintbrush")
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
                    Picker(appState.t("新打开表页的默认每页条数", "Default Page Size for New Table Tabs"), selection: Binding(
                        get: { appState.defaultTablePageSize },
                        set: { appState.setDefaultTablePageSize($0) }
                    )) {
                        ForEach([20, 50, 100, 200, 500, 1000], id: \.self) { size in
                            Text(appState.t("\(size) 行", "\(size) rows")).tag(size)
                        }
                    }
                    .help(appState.t("只影响之后新打开的表页；已打开页签保留自己的每页条数。", "Only affects newly opened table tabs; existing tabs keep their current page size."))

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

                Section(appState.t("安全护栏与 AI 出站脱敏", "Query Safety & AI Privacy")) {
                    Picker(appState.t("无 LIMIT 查询默认安全截断", "Default Safe LIMIT for Unbounded SELECT"), selection: Binding(
                        get: { appState.defaultQueryRowLimit },
                        set: { appState.setDefaultQueryRowLimit($0) }
                    )) {
                        Text("500").tag(500)
                        Text("1,000").tag(1000)
                        Text("5,000").tag(5000)
                        Text(appState.t("不限制", "Unlimited")).tag(0)
                    }

                    Toggle(
                        appState.t("UPDATE / DELETE 执行前自动备份旧行 (Row Undo)", "Auto-Backup Rows Before UPDATE / DELETE (Row Undo)"),
                        isOn: Binding(
                            get: { appState.enableAutoRowUndoBackup },
                            set: { appState.setEnableAutoRowUndoBackup($0) }
                        )
                    )

                    Toggle(
                        appState.t("AI 查询结果出站前强制脱敏（不向云端模型泄露明文）", "Mask Query Results Before Sending to LLM"),
                        isOn: Binding(
                            get: { appState.maskQueryResultsForLLM },
                            set: { appState.setMaskQueryResultsForLLM($0) }
                        )
                    )
                }

                Section(appState.t("常用快捷键速查", "Keyboard Shortcuts")) {
                    LabeledContent("⌘N / ⇧⌘N", value: appState.t("新建连接 / 新建独立工作区窗口", "New Connection / New Window"))
                    LabeledContent("⌘T / ⌘P", value: appState.t("新建 SQL 页签 / 快速跳转表或命令", "New SQL Tab / Quick Open Palette"))
                    LabeledContent("⌘↩ / ⇧⌘↩", value: appState.t("执行当前语句 / 执行全部语句", "Run Current Statement / Run All"))
                    LabeledContent("⌘F / ⌘/", value: appState.t("查找替换 / 注释切换；Tab 展开 sf, selc, agg, lj, cte", "Find & Replace / Comment; Tab expands sf, selc, lj, cte"))
                }
            }
            .formStyle(.grouped)
        }
        .padding()
        .frame(width: 560, height: 560)
    }
}
