import SwiftUI
import AppKit
import TableForgeCore

struct RowInspectorView: View {
    let result: QueryResult
    let rowIndex: Int
    let pendingChanges: PendingChangeSet?
    let isEditable: Bool
    let onUpdateCell: ((_ columnName: String, _ newValue: CellValue) -> Void)?
    let onClose: () -> Void

    @State private var prettyPrintJSON: Bool = true
    @State private var editingColumn: String?
    @State private var draftText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Row #\(rowIndex + 1)", systemImage: "sidebar.right")
                    .font(.headline)
                Spacer()
                Toggle("Pretty JSON", isOn: $prettyPrintJSON)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if rowIndex >= 0 && rowIndex < result.rows.count {
                let row = result.rows[rowIndex]
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(result.columns.enumerated()), id: \.offset) { colIdx, col in
                            if colIdx < row.count {
                                fieldCard(col: col, originalValue: row[colIdx])
                            }
                        }
                    }
                    .padding(12)
                }
            } else {
                ContentUnavailableView("Select a Row", systemImage: "cursorarrow.click")
            }
        }
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func fieldCard(col: ColumnMetadata, originalValue: CellValue) -> some View {
        let value = pendingChanges?.effectiveValue(
            rowIndex: rowIndex,
            column: col.name,
            original: originalValue
        ) ?? originalValue
        let isDirty = pendingChanges?.isCellDirty(rowIndex: rowIndex, column: col.name) ?? false
        let formatted = displayValue(value)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if col.isPrimaryKey {
                    Image(systemName: "key.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Text(col.name)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if isDirty {
                    Text("Modified")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(formatted, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Copy Value")

                if isEditable, !isBlob(value) {
                    Button {
                        if editingColumn == col.name {
                            editingColumn = nil
                        } else {
                            editingColumn = col.name
                            draftText = value.isNull ? "NULL" : value.editableString
                        }
                    } label: {
                        Image(systemName: editingColumn == col.name ? "xmark.circle" : "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Edit Value")
                }
            }

            if editingColumn == col.name {
                TextEditor(text: $draftText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 72, maxHeight: 160)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor.opacity(0.6)))

                HStack {
                    Button("Set NULL") {
                        onUpdateCell?(col.name, .null)
                        editingColumn = nil
                    }
                    .controlSize(.small)
                    Spacer()
                    Button("Apply") {
                        let parsed = CellValue.fromUserInput(draftText, hintType: col.declaredType)
                        onUpdateCell?(col.name, parsed)
                        editingColumn = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                Text(formatted)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(value.isNull ? .tertiary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func isBlob(_ value: CellValue) -> Bool {
        if case .blob = value { return true }
        return false
    }

    private func displayValue(_ value: CellValue) -> String {
        if value.isNull { return "NULL" }
        let raw = value.displayText
        if prettyPrintJSON {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
               let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                return prettyStr
            }
        }
        return raw
    }
}
