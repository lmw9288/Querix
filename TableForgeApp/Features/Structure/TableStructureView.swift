import SwiftUI
import AppKit
import TableForgeCore

struct TableStructureView: View {
    @Environment(AppState.self) private var appState
    let tableName: String

    @State private var structure: TableStructure?
    @State private var selectedSection: SectionTab = .columns
    @State private var errorMessage: String?

    enum SectionTab: String, CaseIterable {
        case columns = "Columns"
        case indexes = "Indexes"
        case foreignKeys = "Foreign Keys"
        case ddl = "DDL"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Section", selection: $selectedSection) {
                    ForEach(SectionTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                Button {
                    appState.openTableData(tableName)
                } label: {
                    Label("Open Data", systemImage: "tablecells")
                }

                Button {
                    Task { await loadStructure() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .padding()
            } else if let structure {
                switch selectedSection {
                case .columns:
                    columnsView(structure.columns)
                case .indexes:
                    indexesView(structure.indexes)
                case .foreignKeys:
                    foreignKeysView(structure.foreignKeys)
                case .ddl:
                    ddlView(structure.ddl ?? "-- DDL not available")
                }
            } else {
                Spacer()
                ProgressView("Loading structure...")
                Spacer()
            }
        }
        .task(id: tableName) {
            await loadStructure()
        }
    }

    private func columnsView(_ columns: [ColumnMetadata]) -> some View {
        Table(columns) {
            TableColumn("Name") { col in
                HStack(spacing: 4) {
                    if col.isPrimaryKey {
                        Image(systemName: "key.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Text(col.name)
                        .font(.system(.body, design: .monospaced))
                }
            }
            TableColumn("Type") { col in
                Text(col.declaredType.isEmpty ? "ANY" : col.declaredType)
                    .font(.system(.body, design: .monospaced))
            }
            TableColumn("Nullable") { col in
                Text(col.isNullable ? "YES" : "NO")
                    .foregroundStyle(col.isNullable ? .secondary : .primary)
            }
            TableColumn("Default") { col in
                Text(col.defaultValue ?? "—")
                    .foregroundStyle(col.defaultValue == nil ? .tertiary : .primary)
                    .font(.system(.body, design: .monospaced))
            }
        }
    }

    private func indexesView(_ indexes: [IndexMetadata]) -> some View {
        Group {
            if indexes.isEmpty {
                ContentUnavailableView("No Indexes", systemImage: "bolt.horizontal")
            } else {
                Table(indexes) {
                    TableColumn("Name") { idx in
                        Text(idx.name).font(.system(.body, design: .monospaced))
                    }
                    TableColumn("Unique") { idx in
                        Text(idx.isUnique ? "UNIQUE" : "NO")
                    }
                    TableColumn("Columns") { idx in
                        Text(idx.columns.joined(separator: ", "))
                    }
                    TableColumn("DDL") { idx in
                        Text(idx.ddl ?? "—")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func foreignKeysView(_ fks: [ForeignKeyMetadata]) -> some View {
        Group {
            if fks.isEmpty {
                ContentUnavailableView("No Foreign Keys", systemImage: "link")
            } else {
                Table(fks) {
                    TableColumn("Column") { fk in
                        Text(fk.fromColumn).font(.system(.body, design: .monospaced))
                    }
                    TableColumn("References") { fk in
                        Text("\(fk.toTable).\(fk.toColumn)").font(.system(.body, design: .monospaced))
                    }
                    TableColumn("On Update", value: \.onUpdate)
                    TableColumn("On Delete", value: \.onDelete)
                }
            }
        }
    }

    private func ddlView(_ ddl: String) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack {
                Spacer()
                Button("Copy DDL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ddl, forType: .string)
                }
            }
            .padding([.top, .trailing], 12)

            ScrollView {
                Text(ddl)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    private func loadStructure() async {
        guard let conn = appState.activeConnection else { return }
        errorMessage = nil
        do {
            structure = try await conn.describeTable(
                database: appState.activeProfile?.databaseName,
                table: tableName
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
