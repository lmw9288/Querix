import SwiftUI
import AppKit
import QuerixCore
import DriverRedis

struct RedisKeyTreeNode: Identifiable, Hashable {
    let id: String
    let label: String
    let fullKey: String?
    let metadata: TableMetadataSummary?
    var children: [RedisKeyTreeNode]?
}

struct RedisBrowserView: View {
    @Environment(AppState.self) private var appState

    @State private var filterText: String = ""
    @State private var delimiter: String = ":"
    @State private var selectedDB: String = "db0"
    @State private var keysMetadata: [TableMetadataSummary] = []
    @State private var loadedKeyNames: Set<String> = []
    @State private var scanCursor: String = "0"
    @State private var hasMoreKeys: Bool = false
    @State private var databaseKeyCount: Int64?
    @State private var isLoadingKeys: Bool = false
    @State private var keysRequestID: UUID?
    @State private var detailRequestID: UUID?
    @State private var hasResolvedInitialDatabaseSelection = false
    @State private var userHasSelectedDatabase = false
    @State private var isApplyingDatabaseSelectionProgrammatically = false

    @State private var selectedKeyName: String?
    @State private var selectedKeyType: String = "STRING"
    @State private var detailPageIndex: Int = 0
    @State private var selectedKeyTTL: Int64 = -1
    @State private var selectedKeyBytes: Int64?
    @State private var keyResult: QueryResult?
    @State private var stringDraft: String = ""
    @State private var prettyJSON: Bool = true
    @State private var ttlInput: String = ""
    @State private var newFieldKey: String = ""
    @State private var newFieldValue: String = ""
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    @State private var showNewKeySheet: Bool = false
    @State private var draftKeyName: String = ""
    @State private var draftKeyType: String = "STRING"
    @State private var draftKeyValue: String = ""
    @State private var draftKeyTTL: String = ""
    @State private var filterReloadTask: Task<Void, Never>?

    private var treeNodes: [RedisKeyTreeNode] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty
            ? keysMetadata
            : keysMetadata.filter { $0.name.lowercased().contains(q) }
        return Self.buildTree(from: filtered, delimiter: delimiter.isEmpty ? ":" : delimiter)
    }

    var body: some View {
        HSplitView {
            leftKeyTreePane
                .frame(minWidth: 270, idealWidth: 320, maxWidth: 420)
            rightKeyInspectorPane
                .frame(minWidth: 420, maxWidth: .infinity)
        }
        .task {
            let initialDB = appState.activeDatabases.first(where: {
                (appState.redisKeyCountsByDatabase[$0] ?? 0) > 0
            }) ?? appState.activeDatabases.first
            if let initialDB {
                if initialDB != selectedDB {
                    isApplyingDatabaseSelectionProgrammatically = true
                    selectedDB = initialDB
                }
            }
            hasResolvedInitialDatabaseSelection = !appState.redisKeyCountsByDatabase.isEmpty
            await reloadKeys()
        }
        .onChange(of: appState.redisKeyCountsByDatabase) { _, counts in
            guard !hasResolvedInitialDatabaseSelection, !userHasSelectedDatabase else { return }
            hasResolvedInitialDatabaseSelection = true
            guard let nonEmptyDB = appState.activeDatabases.first(where: { (counts[$0] ?? 0) > 0 }),
                  nonEmptyDB != selectedDB else { return }
            isApplyingDatabaseSelectionProgrammatically = true
            selectedDB = nonEmptyDB
        }
        .onChange(of: filterText) { _, _ in
            filterReloadTask?.cancel()
            keysRequestID = UUID()
            isLoadingKeys = false
            filterReloadTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await reloadKeys()
            }
        }
        .sheet(isPresented: $showNewKeySheet) {
            newKeySheet
        }
    }

    private var leftKeyTreePane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if appState.availableDatabases.count > 1 || appState.activeDatabases.count > 1 {
                    let dbs = appState.availableDatabases.isEmpty ? appState.activeDatabases : appState.availableDatabases
                    Picker("DB", selection: $selectedDB) {
                        ForEach(dbs, id: \.self) { db in
                            Text(db).tag(db)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 84)
                    .onChange(of: selectedDB) { _, _ in
                        if isApplyingDatabaseSelectionProgrammatically {
                            isApplyingDatabaseSelectionProgrammatically = false
                        } else {
                            userHasSelectedDatabase = true
                            hasResolvedInitialDatabaseSelection = true
                        }
                        keysRequestID = UUID()
                        detailRequestID = UUID()
                        keysMetadata = []
                        databaseKeyCount = nil
                        selectedKeyName = nil
                        detailPageIndex = 0
                        keyResult = nil
                        selectedKeyBytes = nil
                        selectedKeyTTL = -1
                        Task { await reloadKeys() }
                    }
                }

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(appState.t("过滤 Key...", "Filter keys..."), text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if !appState.isReadOnlyEffective {
                    Button {
                        showNewKeySheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(appState.t("新建 Redis Key", "New Redis Key"))
                }

                Button {
                    Task { await reloadKeys() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingKeys)
            }
            .padding(10)

            Divider()

            HStack(spacing: 6) {
                Text(appState.t("分隔符:", "Sep:"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField(":", text: $delimiter)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.mini)
                    .frame(width: 36)
                Spacer()
                Text(keyCountLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)

            Divider()

            if isLoadingKeys && keysMetadata.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if treeNodes.isEmpty && !hasMoreKeys {
                Spacer()
                ContentUnavailableView(appState.t("暂无匹配的 Key", "No Matching Keys"), systemImage: "key")
                Spacer()
            } else {
                List(treeNodes, children: \.children) { node in
                    if let key = node.fullKey {
                        keyTreeRow(node)
                            .onTapGesture {
                                Task { await loadKeyDetail(key) }
                            }
                    } else {
                        keyTreeRow(node)
                    }
                }
                .listStyle(.sidebar)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if hasMoreKeys {
                        Button {
                            Task { await loadMoreKeys() }
                        } label: {
                            HStack(spacing: 7) {
                                if isLoadingKeys {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: filterText.isEmpty ? "arrow.down.circle" : "magnifyingglass")
                                }
                                Text(loadMoreLabel)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isLoadingKeys)
                        .padding(8)
                        .background(.bar)
                    }
                }
            }
        }
    }

    private var rightKeyInspectorPane: some View {
        VStack(spacing: 0) {
            if let key = selectedKeyName {
                HStack(spacing: 10) {
                    typeBadge(selectedKeyType)
                    Text(key)
                        .font(.system(.headline, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()

                    if let bytes = selectedKeyBytes {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                            .font(.caption)
                            .foregroundStyle(selectedKeyTTL >= 0 ? .orange : .secondary)
                        Text(selectedKeyTTL >= 0 ? "\(selectedKeyTTL)s" : appState.t("永不过期", "No Expiry"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(selectedKeyTTL >= 0 ? .orange : .secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(Capsule())

                    if !appState.isReadOnlyEffective {
                        Button(role: .destructive) {
                            Task { await deleteKey(key) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(appState.t("删除 Key", "Delete Key"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if !appState.isReadOnlyEffective {
                    Divider()
                    HStack(spacing: 8) {
                        Text("TTL (sec):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("3600", text: $ttlInput)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 90)
                        Button(appState.t("更新 TTL", "Set TTL")) {
                            Task { await updateTTL(key: key) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button(appState.t("设为永不过期", "Persist")) {
                            Task { await persistKey(key: key) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(selectedKeyTTL < 0)

                        Spacer()

                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(key, forType: .string)
                            statusBanner = appState.t("已复制 Key 名", "Key copied")
                        } label: {
                            Label(appState.t("复制 Key", "Copy Key"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            Task { await loadKeyDetail(key) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
                }

                if let errorMessage {
                    Divider()
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08))
                } else if let statusBanner {
                    Divider()
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.08))
                }

                Divider()

                if selectedKeyType == "STRING" {
                    VStack(spacing: 8) {
                        HStack {
                            Toggle(appState.t("JSON 美化展示", "Pretty JSON"), isOn: $prettyJSON)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            Spacer()
                            if !appState.isReadOnlyEffective {
                                Button(appState.t("保存修改", "Save Value")) {
                                    Task { await saveStringKey(key: key) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 10)

                        TextEditor(text: Binding(
                            get: { prettyJSON ? formatJSONIfValid(stringDraft) : stringDraft },
                            set: { stringDraft = $0 }
                        ))
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                    }
                } else if let keyResult {
                    VStack(spacing: 0) {
                        if !appState.isReadOnlyEffective {
                            HStack(spacing: 6) {
                                if selectedKeyType == "HASH" || selectedKeyType == "ZSET" {
                                    TextField(selectedKeyType == "HASH" ? "field" : "score (e.g. 10)", text: $newFieldKey)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                        .frame(maxWidth: 180)
                                }
                                TextField(selectedKeyType == "HASH" ? "value" : "member / element", text: $newFieldValue)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                Button(appState.t("添加成员", "Add Item")) {
                                    Task { await addCollectionMember(key: key) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(newFieldValue.isEmpty)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            Divider()
                        }

                        FastDataGridView(
                            result: keyResult,
                            pendingChanges: nil,
                            sortOrder: nil,
                            isEditable: false,
                            rowHeight: appState.gridDensity.rowHeight,
                            fontSize: CGFloat(appState.gridFontSize),
                            onEditCell: nil,
                            onToggleDeleteRow: nil,
                            dialect: appState.activeConnection?.dialect,
                            language: appState.language
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        Divider()
                        keyPaginationBar(for: key)
                    }
                }
            } else {
                Spacer()
                ContentUnavailableView(
                    appState.t("选择左侧 Redis Key 查看并编辑", "Select a Redis Key to Inspect & Edit"),
                    systemImage: "square.stack.3d.up"
                )
                Spacer()
            }
        }
    }

    private var newKeySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appState.t("新建 Redis Key", "Create Redis Key"))
                .font(.headline)
            TextField(appState.t("Key 名称（支持 users:1001 层级命名）", "Key name (e.g. users:1001)"), text: $draftKeyName)
                .textFieldStyle(.roundedBorder)
            Picker(appState.t("类型", "Type"), selection: $draftKeyType) {
                Text("STRING").tag("STRING")
                Text("HASH").tag("HASH")
                Text("LIST").tag("LIST")
                Text("SET").tag("SET")
                Text("ZSET").tag("ZSET")
            }
            .pickerStyle(.segmented)
            TextField(draftKeyType == "HASH" ? "field=value" : (draftKeyType == "ZSET" ? "100:member" : appState.t("初始值", "Initial value")), text: $draftKeyValue)
                .textFieldStyle(.roundedBorder)
            TextField(appState.t("TTL 秒数（可选，留空永不过期）", "TTL seconds (optional)"), text: $draftKeyTTL)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(appState.t("取消", "Cancel")) { showNewKeySheet = false }
                Button(appState.t("创建", "Create")) {
                    Task { await createNewKey() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftKeyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func typeBadge(_ type: String) -> some View {
        let upper = type.uppercased()
        let color: Color = {
            switch upper {
            case "HASH": return .purple
            case "LIST": return .blue
            case "SET": return .green
            case "ZSET": return .orange
            default: return .teal
            }
        }()
        return Text(upper)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func reloadKeys() async {
        guard let conn = appState.activeConnection else { return }
        let requestedDB = selectedDB
        let requestID = UUID()
        keysRequestID = requestID
        scanCursor = "0"
        hasMoreKeys = false
        loadedKeyNames = []
        keysMetadata = []
        isLoadingKeys = true
        errorMessage = nil
        defer {
            if keysRequestID == requestID {
                isLoadingKeys = false
            }
        }
        do {
            let countResult = try? await conn.execute(sql: "DBSIZE", database: requestedDB)
            guard keysRequestID == requestID, selectedDB == requestedDB else { return }
            databaseKeyCount = countResult?.rows.first?.first?.int64Value
            try await appendNextKeyPage(connection: conn, database: requestedDB, requestID: requestID)
        } catch {
            guard keysRequestID == requestID, selectedDB == requestedDB else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadMoreKeys() async {
        guard !isLoadingKeys, hasMoreKeys,
              let connection = appState.activeConnection,
              let requestID = keysRequestID else { return }
        let requestedDB = selectedDB
        isLoadingKeys = true
        errorMessage = nil
        defer {
            if keysRequestID == requestID {
                isLoadingKeys = false
            }
        }
        do {
            try await appendNextKeyPage(connection: connection, database: requestedDB, requestID: requestID)
        } catch {
            guard keysRequestID == requestID, selectedDB == requestedDB else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func appendNextKeyPage(
        connection: any DatabaseConnection,
        database: String,
        requestID: UUID
    ) async throws {
        guard let redisConnection = connection as? RedisDriverConnection else {
            throw DatabaseError.unsupportedFeature("The active connection is not a Redis connection.")
        }
        let page = try await redisConnection.scanKeyPage(
            database: database,
            cursor: scanCursor,
            count: 200,
            matchPattern: Self.redisMatchPattern(for: filterText)
        )
        guard keysRequestID == requestID, selectedDB == database else { return }
        let newMetadata = page.keys.compactMap { key -> TableMetadataSummary? in
            guard loadedKeyNames.insert(key).inserted else { return nil }
            return TableMetadataSummary(
                database: database,
                schema: database,
                name: key,
                kind: .key,
                engine: "Redis KEY",
                rowCountEstimate: nil,
                dataBytes: nil,
                indexBytes: nil,
                totalBytes: nil,
                comment: nil,
                columnCount: nil
            )
        }
        keysMetadata.append(contentsOf: newMetadata)
        scanCursor = page.cursor
        hasMoreKeys = page.cursor != "0"
    }

    private func loadKeyDetail(_ key: String, pageIndex requestedPageIndex: Int? = nil) async {
        guard let conn = appState.activeConnection else { return }
        let requestedDB = selectedDB
        let pageIndexForRequest: Int
        if selectedKeyName != key {
            detailPageIndex = 0
            pageIndexForRequest = 0
        } else {
            pageIndexForRequest = requestedPageIndex ?? detailPageIndex
        }
        let requestID = UUID()
        detailRequestID = requestID
        if selectedKeyName != key {
            keyResult = nil
            selectedKeyTTL = -1
            selectedKeyBytes = nil
            stringDraft = ""
        }
        selectedKeyName = key
        errorMessage = nil
        statusBanner = nil

        if let meta = keysMetadata.first(where: { $0.name == key }) {
            selectedKeyType = (meta.engine ?? "Redis KEY").replacingOccurrences(of: "Redis ", with: "").uppercased()
            selectedKeyBytes = meta.dataBytes
        }

        do {
            let typeResult = try await conn.execute(sql: "TYPE \(quoteRedisArg(key))", database: requestedDB)
            guard detailRequestID == requestID, selectedKeyName == key, selectedDB == requestedDB else { return }
            selectedKeyType = typeResult.rows.first?.first?.displayText.uppercased() ?? "KEY"

            let ttlRes = try await conn.execute(sql: "TTL \(quoteRedisArg(key))", database: requestedDB)
            guard detailRequestID == requestID, selectedKeyName == key, selectedDB == requestedDB else { return }
            selectedKeyTTL = ttlRes.rows.first?.first.flatMap { Int64($0.displayText) } ?? -1
            ttlInput = selectedKeyTTL >= 0 ? String(selectedKeyTTL) : ""

            let memoryResult = try? await conn.execute(sql: "MEMORY USAGE \(quoteRedisArg(key))", database: requestedDB)
            guard detailRequestID == requestID, selectedKeyName == key, selectedDB == requestedDB else { return }
            selectedKeyBytes = memoryResult?.rows.first?.first?.int64Value

            let data = try await conn.fetchTableData(
                database: requestedDB,
                table: key,
                page: PageRequest(offset: pageIndexForRequest * 500, limit: 500),
                sort: nil,
                filter: nil
            )
            guard detailRequestID == requestID, selectedKeyName == key, selectedDB == requestedDB else { return }
            keyResult = data
            detailPageIndex = pageIndexForRequest
            if selectedKeyType == "STRING" {
                stringDraft = data.rows.first?.last?.displayText ?? ""
            }
        } catch {
            guard detailRequestID == requestID, selectedDB == requestedDB else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func saveStringKey(key: String) async {
        guard let conn = appState.activeConnection else { return }
        do {
            _ = try await conn.execute(sql: "SET \(quoteRedisArg(key)) \(quoteRedisArg(stringDraft))", database: selectedDB)
            statusBanner = appState.t("已保存 STRING 值", "Saved STRING value")
            await loadKeyDetail(key)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateTTL(key: String) async {
        guard let conn = appState.activeConnection,
              let secs = Int64(ttlInput.trimmingCharacters(in: .whitespacesAndNewlines)),
              secs > 0 else { return }
        do {
            _ = try await conn.execute(sql: "EXPIRE \(quoteRedisArg(key)) \(secs)", database: selectedDB)
            selectedKeyTTL = secs
            statusBanner = appState.t("已更新过期时间：\(secs)s", "TTL updated to \(secs)s")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persistKey(key: String) async {
        guard let conn = appState.activeConnection else { return }
        do {
            _ = try await conn.execute(sql: "PERSIST \(quoteRedisArg(key))", database: selectedDB)
            selectedKeyTTL = -1
            ttlInput = ""
            statusBanner = appState.t("已取消过期时间", "Key set to persistent")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteKey(_ key: String) async {
        guard let conn = appState.activeConnection else { return }
        do {
            _ = try await conn.execute(sql: "DEL \(quoteRedisArg(key))", database: selectedDB)
            selectedKeyName = nil
            keyResult = nil
            await reloadKeys()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addCollectionMember(key: String) async {
        guard let conn = appState.activeConnection else { return }
        let cmd: String
        switch selectedKeyType {
        case "HASH":
            cmd = "HSET \(quoteRedisArg(key)) \(quoteRedisArg(newFieldKey)) \(quoteRedisArg(newFieldValue))"
        case "LIST":
            cmd = "RPUSH \(quoteRedisArg(key)) \(quoteRedisArg(newFieldValue))"
        case "SET":
            cmd = "SADD \(quoteRedisArg(key)) \(quoteRedisArg(newFieldValue))"
        case "ZSET":
            let score = Double(newFieldKey) ?? 0
            cmd = "ZADD \(quoteRedisArg(key)) \(score) \(quoteRedisArg(newFieldValue))"
        default:
            return
        }
        do {
            _ = try await conn.execute(sql: cmd, database: selectedDB)
            newFieldKey = ""
            newFieldValue = ""
            await loadKeyDetail(key)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createNewKey() async {
        guard let conn = appState.activeConnection else { return }
        let requestedDB = selectedDB
        let key = draftKeyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let cmd: String
        switch draftKeyType {
        case "HASH":
            let parts = draftKeyValue.split(separator: "=", maxSplits: 1).map(String.init)
            cmd = "HSET \(quoteRedisArg(key)) \(quoteRedisArg(parts.first ?? "field")) \(quoteRedisArg(parts.count > 1 ? parts[1] : ""))"
        case "LIST":
            cmd = "RPUSH \(quoteRedisArg(key)) \(quoteRedisArg(draftKeyValue.isEmpty ? "item1" : draftKeyValue))"
        case "SET":
            cmd = "SADD \(quoteRedisArg(key)) \(quoteRedisArg(draftKeyValue.isEmpty ? "member1" : draftKeyValue))"
        case "ZSET":
            let parts = draftKeyValue.split(separator: ":", maxSplits: 1).map(String.init)
            let score = Double(parts.first ?? "0") ?? 0
            let mem = parts.count > 1 ? parts[1] : draftKeyValue
            cmd = "ZADD \(quoteRedisArg(key)) \(score) \(quoteRedisArg(mem.isEmpty ? "member1" : mem))"
        default:
            cmd = "SET \(quoteRedisArg(key)) \(quoteRedisArg(draftKeyValue))"
        }
        do {
            _ = try await conn.execute(sql: cmd, database: requestedDB)
            if let ttl = Int64(draftKeyTTL.trimmingCharacters(in: .whitespacesAndNewlines)), ttl > 0 {
                _ = try? await conn.execute(sql: "EXPIRE \(quoteRedisArg(key)) \(ttl)", database: requestedDB)
            }
            showNewKeySheet = false
            draftKeyName = ""
            draftKeyValue = ""
            draftKeyTTL = ""
            await reloadKeys()
            await loadKeyDetail(key)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func quoteRedisArg(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func formatJSONIfValid(_ text: String) -> String {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return text
        }
        return str
    }

    private var keyCountLabel: String {
        if let databaseKeyCount {
            let progressNote = hasMoreKeys ? appState.t(" · 还有未扫描", " · more to scan") : ""
            if filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return appState.t(
                    "已加载 \(keysMetadata.count) / 共 \(databaseKeyCount) 个 Key\(progressNote)",
                    "Loaded \(keysMetadata.count) / \(databaseKeyCount) keys\(progressNote)"
                )
            }
            return appState.t(
                "已加载 \(keysMetadata.count) 个匹配 Key\(progressNote)",
                "Loaded \(keysMetadata.count) matching keys\(progressNote)"
            )
        }
        return appState.t("\(keysMetadata.count) 个 Key", "\(keysMetadata.count) key(s)")
    }

    private var loadMoreLabel: String {
        if !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return appState.t("继续扫描以搜索", "Scan more to search")
        }
        return appState.t("加载更多 Key", "Load more keys")
    }

    private static func redisMatchPattern(for query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var pattern = "*"
        for scalar in trimmed.unicodeScalars {
            let value = scalar.value
            if (65...90).contains(value) || (97...122).contains(value) {
                let character = String(scalar)
                pattern += "[\(character.lowercased())\(character.uppercased())]"
            } else {
                if [0x5C, 0x2A, 0x3F, 0x5B, 0x5D].contains(value) {
                    pattern.append("\\")
                }
                pattern.unicodeScalars.append(scalar)
            }
        }
        pattern.append("*")
        return pattern
    }

    private func keyTreeRow(_ node: RedisKeyTreeNode) -> some View {
        HStack(spacing: 6) {
            if let meta = node.metadata {
                typeBadge((meta.engine ?? "Redis KEY").replacingOccurrences(of: "Redis ", with: ""))
                Text(node.label)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                Spacer()
            } else {
                Image(systemName: "folder.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(node.label)
                    .font(.callout.weight(.medium))
                Spacer()
                if let count = node.children?.count {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .contentShape(Rectangle())
        .listRowBackground(node.fullKey == selectedKeyName ? Color.accentColor.opacity(0.15) : Color.clear)
    }

    private func keyPaginationBar(for key: String) -> some View {
        let total = keyResult?.totalRowCount ?? 0
        let start = total == 0 ? 0 : Int64(detailPageIndex * 500 + 1)
        let end = min(total, Int64((detailPageIndex + 1) * 500))

        return HStack(spacing: 8) {
            Text(appState.t("第 \(start)–\(end) 项，共 \(total) 项", "Rows \(start)–\(end) of \(total)"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button(appState.t("上一页", "Previous")) {
                Task { await loadKeyDetail(key, pageIndex: max(0, detailPageIndex - 1)) }
            }
            .disabled(detailPageIndex == 0)
            Button(appState.t("下一页", "Next")) {
                Task { await loadKeyDetail(key, pageIndex: detailPageIndex + 1) }
            }
            .disabled(Int64((detailPageIndex + 1) * 500) >= total)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    static func buildTree(from metadata: [TableMetadataSummary], delimiter: String) -> [RedisKeyTreeNode] {
        final class BuilderNode {
            let segment: String
            var fullKey: String?
            var metadata: TableMetadataSummary?
            var children: [String: BuilderNode] = [:]
            init(segment: String) { self.segment = segment }
        }

        let root = BuilderNode(segment: "")
        for meta in metadata {
            let parts = meta.name.components(separatedBy: delimiter).filter { !$0.isEmpty }
            let segments = parts.isEmpty ? [meta.name] : parts
            var cursor = root
            for (idx, seg) in segments.enumerated() {
                if cursor.children[seg] == nil {
                    cursor.children[seg] = BuilderNode(segment: seg)
                }
                cursor = cursor.children[seg]!
                if idx == segments.count - 1 {
                    cursor.fullKey = meta.name
                    cursor.metadata = meta
                }
            }
        }

        func convert(_ node: BuilderNode, path: String) -> [RedisKeyTreeNode] {
            node.children.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { key in
                let child = node.children[key]!
                let nextPath = path.isEmpty ? key : "\(path)\(delimiter)\(key)"
                let childNodes = convert(child, path: nextPath)
                return RedisKeyTreeNode(
                    id: child.fullKey ?? "folder:\(nextPath)",
                    label: child.segment,
                    fullKey: child.fullKey,
                    metadata: child.metadata,
                    children: childNodes.isEmpty ? nil : childNodes
                )
            }
        }

        return convert(root, path: "")
    }
}
