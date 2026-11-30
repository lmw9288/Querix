import SwiftUI
import AppKit
import TableForgeCore

struct DocumentTreeNode: Identifiable, Hashable {
    let id: String
    let key: String
    let path: String
    let typeBadge: String
    let previewValue: String
    var children: [DocumentTreeNode]?
}

/// Interactive collapsible tree browser for MongoDB BSON documents and nested JSON columns.
struct MongoDocumentTreeView: View {
    let result: QueryResult
    let language: AppLanguage

    @State private var searchText: String = ""
    @State private var statusMessage: String?

    private var documentNodes: [DocumentTreeNode] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nodes = result.rows.enumerated().map { rowIdx, row -> DocumentTreeNode in
            var dict: [String: Any] = [:]
            for (colIdx, col) in result.columns.enumerated() where colIdx < row.count {
                let text = row[colIdx].displayText
                if (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")),
                   let data = text.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) {
                    dict[col.name] = parsed
                } else {
                    switch row[colIdx] {
                    case .null: dict[col.name] = NSNull()
                    case .integer(let v): dict[col.name] = v
                    case .real(let v): dict[col.name] = v
                    case .boolean(let v): dict[col.name] = v
                    default: dict[col.name] = text
                    }
                }
            }
            let objToRender: Any = (dict.count == 1 && (dict["document"] is [String: Any]))
                ? (dict["document"] ?? dict)
                : dict
            let rowLabel = "_id"
            let idVal = ((objToRender as? [String: Any])?[rowLabel]).map { "\($0)" } ?? "Row \(rowIdx + 1)"
            let children = Self.buildNodes(from: objToRender, parentPath: "[\(rowIdx)]")
            return DocumentTreeNode(
                id: "doc_\(rowIdx)",
                key: idVal,
                path: "[\(rowIdx)]",
                typeBadge: "{}",
                previewValue: language.t("\(children.count) 个字段", "\(children.count) fields"),
                children: children.isEmpty ? nil : children
            )
        }

        if q.isEmpty { return nodes }
        return nodes.filter { Self.nodeMatches($0, query: q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "curlybraces")
                    .foregroundStyle(.purple)
                Text(language.t("文档树浏览器 (JSON / BSON)", "Document Tree View"))
                    .font(.caption.weight(.semibold))

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField(language.t("搜索字段或值...", "Search key or value..."), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: 220)

                Spacer()

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                Text(language.t("\(documentNodes.count) 份文档", "\(documentNodes.count) document(s)"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

            Divider()

            if documentNodes.isEmpty {
                Spacer()
                ContentUnavailableView(language.t("无匹配文档", "No Matching Documents"), systemImage: "doc.text.magnifyingglass")
                Spacer()
            } else {
                List(documentNodes, children: \.children) { node in
                    HStack(spacing: 8) {
                        Text(node.typeBadge)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(badgeColor(for: node.typeBadge).opacity(0.16))
                            .foregroundStyle(badgeColor(for: node.typeBadge))
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                        Text(node.key)
                            .font(.system(.callout, design: .monospaced).weight(.medium))

                        Spacer()

                        Text(node.previewValue)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    .contextMenu {
                        Button(language.t("复制值", "Copy Value")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(node.previewValue, forType: .string)
                            statusMessage = language.t("已复制值", "Value copied")
                        }
                        Button(language.t("复制字段路径", "Copy Path")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(node.path, forType: .string)
                            statusMessage = language.t("已复制路径", "Path copied")
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private func badgeColor(for badge: String) -> Color {
        switch badge {
        case "{}": return .purple
        case "[]": return .indigo
        case "123": return .blue
        case "tf": return .orange
        case "null": return .secondary
        default: return .green
        }
    }

    private static func buildNodes(from value: Any, parentPath: String) -> [DocumentTreeNode] {
        if let dict = value as? [String: Any] {
            return dict.keys.sorted().map { k in
                let childVal = dict[k]!
                let path = "\(parentPath).\(k)"
                return wrapNode(key: k, value: childVal, path: path)
            }
        }
        if let arr = value as? [Any] {
            return arr.enumerated().map { idx, elem in
                wrapNode(key: "[\(idx)]", value: elem, path: "\(parentPath)[\(idx)]")
            }
        }
        return []
    }

    private static func wrapNode(key: String, value: Any, path: String) -> DocumentTreeNode {
        if let dict = value as? [String: Any] {
            let children = buildNodes(from: dict, parentPath: path)
            return DocumentTreeNode(
                id: path,
                key: key,
                path: path,
                typeBadge: "{}",
                previewValue: "{ \(children.count) keys }",
                children: children.isEmpty ? nil : children
            )
        }
        if let arr = value as? [Any] {
            let children = buildNodes(from: arr, parentPath: path)
            return DocumentTreeNode(
                id: path,
                key: key,
                path: path,
                typeBadge: "[]",
                previewValue: "[ \(children.count) items ]",
                children: children.isEmpty ? nil : children
            )
        }
        if value is NSNull {
            return DocumentTreeNode(id: path, key: key, path: path, typeBadge: "null", previewValue: "NULL")
        }
        if let b = value as? Bool {
            return DocumentTreeNode(id: path, key: key, path: path, typeBadge: "tf", previewValue: b ? "true" : "false")
        }
        if let num = value as? NSNumber {
            // Distinguish CFBoolean from numeric NSNumber safely
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return DocumentTreeNode(id: path, key: key, path: path, typeBadge: "tf", previewValue: num.boolValue ? "true" : "false")
            }
            return DocumentTreeNode(id: path, key: key, path: path, typeBadge: "123", previewValue: num.stringValue)
        }
        return DocumentTreeNode(id: path, key: key, path: path, typeBadge: "abc", previewValue: "\(value)")
    }

    private static func nodeMatches(_ node: DocumentTreeNode, query: String) -> Bool {
        if node.key.lowercased().contains(query) || node.previewValue.lowercased().contains(query) {
            return true
        }
        if let children = node.children {
            return children.contains(where: { nodeMatches($0, query: query) })
        }
        return false
    }
}
