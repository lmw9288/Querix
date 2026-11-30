import SwiftUI
import AppKit
import TableForgeCore

struct CellTransformBar: View {
    let rowIndex: Int
    let column: ColumnMetadata
    let value: CellValue
    let isEditable: Bool
    let onApplyValue: ((CellValue) -> Void)?
    let onClose: () -> Void

    @State private var isExpanded: Bool = true
    @State private var copiedTargetID: String?
    @State private var previewingTarget: CellTransformTarget?

    private var analysis: CellTransformAnalysis {
        CellDataTransformer.analyze(value, columnHintType: column.declaredType)
    }

    var body: some View {
        let current = analysis

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Color.accentColor)
                    .font(.caption.weight(.semibold))

                Text("R\(rowIndex + 1) · \(column.name)")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))

                if !column.declaredType.isEmpty {
                    Text(column.declaredType)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Divider()
                    .frame(height: 12)

                HStack(spacing: 4) {
                    Text("Detected:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(current.detectedKinds.prefix(3), id: \.self) { kind in
                        Text(kind.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                }

                Text(current.summary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                Text("\(current.targets.count) targets")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(isExpanded ? "Collapse Converter" : "Expand Converter")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Close Cell Converter")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            if isExpanded {
                Divider()

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(current.targets) { target in
                            targetRow(target)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .frame(minHeight: 110, maxHeight: 165)
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .popover(item: $previewingTarget) { target in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(target.title)
                        .font(.headline)
                    Spacer()
                    Button("Copy") {
                        copyText(target.targetValue.displayText, id: target.id)
                    }
                    if isEditable, let onApplyValue {
                        Button("Apply to Cell") {
                            onApplyValue(target.targetValue)
                            previewingTarget = nil
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                Divider()
                ScrollView {
                    Text(target.previewText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .frame(width: 440, height: 280)
        }
    }

    @ViewBuilder
    private func targetRow(_ target: CellTransformTarget) -> some View {
        let singleLine = target.previewText
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: "")

        HStack(spacing: 8) {
            Text(target.category)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 4))

            Text(target.title)
                .font(.caption.weight(.medium))
                .frame(width: 175, alignment: .leading)
                .lineLimit(1)

            Text(singleLine)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    previewingTarget = target
                }
                .help("Click to inspect full converted value")

            if copiedTargetID == target.id {
                Text("Copied")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            }

            Button {
                previewingTarget = target
            } label: {
                Image(systemName: "eye")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Inspect Full Output")

            Button {
                copyText(target.targetValue.displayText, id: target.id)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            if isEditable, let onApplyValue {
                Button {
                    onApplyValue(target.targetValue)
                } label: {
                    Label("Apply", systemImage: "checkmark")
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private func copyText(_ text: String, id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedTargetID = id
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedTargetID == id {
                copiedTargetID = nil
            }
        }
    }
}
