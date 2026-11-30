import SwiftUI
import AppKit
import TableForgeCore

struct CellQuickLookSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let rowIndex: Int
    let column: ColumnMetadata
    let value: CellValue
    let isEditable: Bool
    let onApplyValue: ((CellValue) -> Void)?

    enum ViewTab: String, CaseIterable, Identifiable {
        case text
        case json
        case hex
        case image
        var id: String { rawValue }
    }

    @State private var selectedTab: ViewTab = .text
    @State private var draftText: String = ""
    @State private var jsonSearch: String = ""

    private var rawBytes: Data {
        switch value {
        case .blob(let data): return data
        case .null: return Data()
        default: return Data(value.displayText.utf8)
        }
    }

    private var decodedImage: NSImage? {
        if case .blob(let data) = value, let img = NSImage(data: data) {
            return img
        }
        if case .text(let s) = value {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("data:image/"), let comma = trimmed.firstIndex(of: ",") {
                let b64 = String(trimmed[trimmed.index(after: comma)...])
                if let d = Data(base64Encoded: b64), let img = NSImage(data: d) { return img }
            } else if trimmed.count > 40, let d = Data(base64Encoded: trimmed), let img = NSImage(data: d) {
                return img
            }
        }
        return nil
    }

    private var parsedJSONObject: Any? {
        guard case .text(let s) = value else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "eye.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appState.t("第 \(rowIndex + 1) 行 · \(column.name)", "Row #\(rowIndex + 1) · \(column.name)"))
                        .font(.headline)
                    Text("\(column.declaredType.isEmpty ? "ANY" : column.declaredType) · \(rawBytes.count) bytes")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("", selection: $selectedTab) {
                    Text(appState.t("文本 / 编辑", "Text / Edit")).tag(ViewTab.text)
                    if parsedJSONObject != nil {
                        Text(appState.t("JSON 树", "JSON Tree")).tag(ViewTab.json)
                    }
                    if decodedImage != nil {
                        Text(appState.t("图片", "Image")).tag(ViewTab.image)
                    }
                    Text("Hex").tag(ViewTab.hex)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                Button(appState.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value.displayText, forType: .string)
                }

                Button(appState.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            Group {
                switch selectedTab {
                case .text:
                    textEditorPane
                case .json:
                    if let obj = parsedJSONObject {
                        jsonTreePane(obj)
                    } else {
                        textEditorPane
                    }
                case .image:
                    if let img = decodedImage {
                        imagePane(img)
                    } else {
                        textEditorPane
                    }
                case .hex:
                    hexPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isEditable, let onApplyValue, selectedTab == .text {
                Divider()
                HStack {
                    Button(appState.t("设为 NULL", "Set NULL")) {
                        onApplyValue(.null)
                        dismiss()
                    }
                    Spacer()
                    Button(appState.t("格式化 JSON", "Pretty JSON")) {
                        if let obj = parsedJSONObject,
                           let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                           let str = String(data: data, encoding: .utf8) {
                            draftText = str
                        }
                    }
                    .disabled(parsedJSONObject == nil)

                    Button(appState.t("应用修改", "Apply Changes")) {
                        let parsed = CellValue.fromUserInput(draftText, hintType: column.declaredType)
                        onApplyValue(parsed)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .frame(width: 700, height: 520)
        .onAppear {
            if let obj = parsedJSONObject,
               let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                draftText = str
                selectedTab = .json
            } else if decodedImage != nil {
                draftText = value.editableString
                selectedTab = .image
            } else if case .blob = value {
                draftText = value.editableString
                selectedTab = .hex
            } else {
                draftText = value.isNull ? "NULL" : value.editableString
                selectedTab = .text
            }
        }
    }

    private var textEditorPane: some View {
        TextEditor(text: $draftText)
            .font(.system(.body, design: .monospaced))
            .padding(8)
    }

    private func jsonTreePane(_ object: Any) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(appState.t("筛选 JSON 键或值...", "Filter JSON keys or values..."), text: $jsonSearch)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    JSONTreeRow(key: "root", value: object, searchQuery: jsonSearch, depth: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func imagePane(_ image: NSImage) -> some View {
        VStack(spacing: 12) {
            Text("\(Int(image.size.width)) × \(Int(image.size.height)) px")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
        }
    }

    private var hexPane: some View {
        ScrollView {
            Text(formatHexDump(rawBytes.prefix(8192)))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
    }

    private func formatHexDump(_ data: Data) -> String {
        guard !data.isEmpty else { return appState.t("<空字节>", "<empty>") }
        let bytes = Array(data)
        var lines: [String] = []
        var offset = 0
        while offset < bytes.count {
            let chunk = Array(bytes[offset..<min(bytes.count, offset + 16)])
            let hexPart = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
                .padding(toLength: 16 * 3 - 1, withPad: " ", startingAt: 0)
            let asciiPart = chunk.map { b -> String in
                (b >= 32 && b < 127) ? String(UnicodeScalar(b)) : "."
            }.joined()
            lines.append(String(format: "%08x  %@  |%@|", offset, hexPart, asciiPart))
            offset += 16
        }
        return lines.joined(separator: "\n")
    }
}

private struct JSONTreeRow: View {
    let key: String
    let value: Any
    let searchQuery: String
    let depth: Int

    @State private var isExpanded: Bool = true

    var body: some View {
        if let dict = value as? [String: Any] {
            let keys = dict.keys.sorted().filter { k in
                matchesSearch(k) || matchesSearch(String(describing: dict[k] ?? ""))
            }
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(keys, id: \.self) { k in
                        if let v = dict[k] {
                            JSONTreeRow(key: k, value: v, searchQuery: searchQuery, depth: depth + 1)
                        }
                    }
                }
                .padding(.leading, 14)
            } label: {
                Text("\(key) {\(dict.count)}")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
            }
        } else if let arr = value as? [Any] {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(arr.enumerated()), id: \.offset) { idx, item in
                        JSONTreeRow(key: "[\(idx)]", value: item, searchQuery: searchQuery, depth: depth + 1)
                    }
                }
                .padding(.leading, 14)
            } label: {
                Text("\(key) [\(arr.count)]")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
            }
        } else if matchesSearch(key) || matchesSearch(formattedScalar) {
            HStack(alignment: .top, spacing: 6) {
                Text("\(key):")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                Text(formattedScalar)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(scalarColor)
                    .textSelection(.enabled)
            }
        }
    }

    private var formattedScalar: String {
        if value is NSNull { return "null" }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return "\"\(String(describing: value))\""
    }

    private var scalarColor: Color {
        if value is NSNull { return .secondary }
        if value is NSNumber { return .blue }
        return .green
    }

    private func matchesSearch(_ text: String) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty || text.lowercased().contains(q)
    }
}
