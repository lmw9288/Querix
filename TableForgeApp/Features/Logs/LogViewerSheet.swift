import SwiftUI
import AppKit
import TableForgeCore

struct LogViewerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [LogEntry] = []
    @State private var minimumLevel: LogLevel = .debug
    @State private var searchText: String = ""
    @State private var isLiveTail: Bool = true

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(appState.t("应用日志", "Application Logs"), systemImage: "doc.text.magnifyingglass")
                    .font(.headline)

                Text(AppLogger.shared.logFileURL.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button(appState.t("在访达中显示", "Reveal in Finder")) {
                    revealLogFile()
                }
                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            HStack(spacing: 10) {
                Picker(appState.t("级别", "Level"), selection: $minimumLevel) {
                    Text(appState.t("全部 (Debug+)", "All (Debug+)")).tag(LogLevel.debug)
                    Text("Info+").tag(LogLevel.info)
                    Text(appState.t("Warning+", "Warning+")).tag(LogLevel.warning)
                    Text(appState.t("仅 Error", "Error Only")).tag(LogLevel.error)
                }
                .labelsHidden()
                .frame(width: 140)
                .onChange(of: minimumLevel) { _, _ in reload() }

                TextField(appState.t("筛选日志...", "Filter logs..."), text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    reload()
                } label: {
                    Label(appState.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }

                Toggle(appState.t("实时跟踪", "Live Tail"), isOn: $isLiveTail)
                    .toggleStyle(.checkbox)

                Button(appState.t("复制全部", "Copy All")) {
                    copyDisplayedLogs()
                }

                Button(appState.t("导出...", "Save...")) {
                    exportLogsToFile()
                }

                Button(appState.t("清空", "Clear"), role: .destructive) {
                    AppLogger.shared.clear()
                    reload()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if filteredEntries.isEmpty {
                ContentUnavailableView(
                    appState.t("暂无日志", "No Log Entries"),
                    systemImage: "doc.text",
                    description: Text(appState.t("当前筛选条件下没有日志条目。", "No entries match the current filter."))
                )
            } else {
                List(filteredEntries) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(dateFormatter.string(from: entry.timestamp))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 82, alignment: .leading)

                        Text(entry.level.rawValue)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(color(for: entry.level).opacity(0.16))
                            .foregroundStyle(color(for: entry.level))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .frame(width: 48)

                        Text(entry.category)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)

                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 860, height: 540)
        .onAppear {
            reload()
        }
        .task(id: isLiveTail) {
            guard isLiveTail else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if !Task.isCancelled {
                    reload()
                }
            }
        }
    }

    private var filteredEntries: [LogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = entries.reversed()
        guard !query.isEmpty else { return Array(base) }
        return base.filter {
            $0.category.lowercased().contains(query) || $0.message.lowercased().contains(query)
        }
    }

    private func reload() {
        entries = AppLogger.shared.recentEntries(minimumLevel: minimumLevel)
    }

    private func revealLogFile() {
        let url = AppLogger.shared.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func exportLogsToFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "tableforge-logs.log"
        if panel.runModal() == .OK, let url = panel.url {
            let text = filteredEntries.map { entry in
                "[\(dateFormatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(entry.category)] \(entry.message)"
            }.joined(separator: "\n")
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func copyDisplayedLogs() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let text = filteredEntries.reversed().map { $0.formattedLine(using: formatter) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}
