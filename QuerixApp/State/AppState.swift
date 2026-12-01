import Foundation
import Observation
import AppKit
import QuerixCore
import DriverSQLite
import DriverPostgres
import DriverMySQL
import DriverRedis
import DriverDuckDB
import DriverClickHouse
import DriverMongoDB
import SecurityStore
import AIAssistant

enum TableStructureSection: String {
    case columns
    case indexes
}

struct TableStructureNavigationRequest: Equatable {
    let id: UUID
    let tabID: UUID
    let section: TableStructureSection
}

enum WorkspaceTabKind: Hashable, Identifiable {
    case tableMetadata(id: UUID, database: String?)
    case tableData(id: UUID, database: String?, tableName: String)
    case tableStructure(id: UUID, database: String?, tableName: String)
    case sqlConsole(id: UUID, database: String?, title: String)
    case erDiagram(id: UUID, database: String?)
    case notebook(id: UUID, notebookID: UUID, title: String)
    case dashboard(id: UUID, database: String?)
    case redisBrowser(id: UUID)

    var id: UUID {
        switch self {
        case .tableMetadata(let id, _),
             .tableData(let id, _, _),
             .tableStructure(let id, _, _),
             .sqlConsole(let id, _, _),
             .erDiagram(let id, _),
             .notebook(let id, _, _),
             .dashboard(let id, _),
             .redisBrowser(let id):
            return id
        }
    }

    var database: String? {
        switch self {
        case .tableMetadata(_, let db),
             .tableData(_, let db, _),
             .tableStructure(_, let db, _),
             .sqlConsole(_, let db, _),
             .erDiagram(_, let db),
             .dashboard(_, let db):
            return db
        case .notebook, .redisBrowser:
            return nil
        }
    }

    func displayTitle(showDatabasePrefix: Bool, selectedDatabase: String? = nil, language: AppLanguage = .zhHans) -> String {
        switch self {
        case .tableMetadata(_, let db):
            let resolved = db ?? selectedDatabase
            if let resolved {
                return showDatabasePrefix ? (language.t("表清单: \(resolved)", "Tables: \(resolved)")) : (language.t("表清单 (\(resolved))", "Tables (\(resolved))"))
            }
            return language.t("表元数据", "Tables")
        case .tableData(_, let db, let tableName):
            return (showDatabasePrefix && db != nil) ? "\(db!).\(tableName)" : tableName
        case .tableStructure(_, let db, let tableName):
            let prefix = (showDatabasePrefix && db != nil) ? "\(db!)." : ""
            return "\(prefix)\(tableName) (\(language.t("结构", "Schema")))"
        case .sqlConsole(_, let db, let title):
            return (showDatabasePrefix && db != nil) ? "\(title) [\(db!)]" : title
        case .erDiagram(_, let db):
            return (showDatabasePrefix && db != nil) ? "ER: \(db!)" : language.t("ER 关系图", "ER Diagram")
        case .notebook(_, _, let title):
            return title
        case .dashboard(_, let db):
            return (showDatabasePrefix && db != nil) ? "\(language.t("监控看板", "Dashboard")) [\(db!)]" : language.t("监控看板", "Dashboard")
        case .redisBrowser:
            return language.t("Redis 键值浏览器", "Redis Browser")
        }
    }

    var iconName: String {
        switch self {
        case .tableMetadata: return "list.bullet.below.rectangle"
        case .tableData: return "tablecells"
        case .tableStructure: return "list.bullet.rectangle"
        case .sqlConsole: return "terminal"
        case .erDiagram: return "point.3.connected.trianglepath.dotted"
        case .notebook: return "book.pages"
        case .dashboard: return "square.grid.2x2.fill"
        case .redisBrowser: return "square.stack.3d.up"
        }
    }
}

struct PendingDangerPrompt: Identifiable {
    let id = UUID()
    let statements: [String]
    let warning: String
    let expectedConfirmName: String?
    let onConfirm: @MainActor () -> Void

    init(
        statements: [String],
        warning: String,
        expectedConfirmName: String? = nil,
        onConfirm: @escaping @MainActor () -> Void
    ) {
        self.statements = statements
        self.warning = warning
        self.expectedConfirmName = expectedConfirmName
        self.onConfirm = onConfirm
    }
}

struct MockDataTarget: Identifiable, Hashable {
    let id = UUID()
    let database: String?
    let tableName: String
}

struct ObjectDefinitionTarget: Identifiable, Hashable {
    let id = UUID()
    let database: String?
    let object: DatabaseObjectSummary
}

struct PinnedQueryResult: Identifiable, Hashable {
    let id: UUID
    var title: String
    var result: QueryResult
    let pinnedAt: Date

    init(id: UUID = UUID(), title: String, result: QueryResult, pinnedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.result = result
        self.pinnedAt = pinnedAt
    }
}

struct SQLConsoleSession {
    var sqlText: String
    var database: String?
    var results: [QueryResult] = []
    var selectedResultIndex: Int = 0
    var errorMessage: String?
    var statusBanner: String?
    var pinnedResults: [PinnedQueryResult] = []
    var autoCommit: Bool = true
    var inManualTransaction: Bool = false
    var lastParameterValues: [String: String] = [:]
}

struct TableDataViewState {
    var pageIndex: Int = 0
    var pageSize: Int = 20
    var sortOrder: TableSortOrder?
    var sortOrders: [TableSortOrder] = []
    var filterColumn: String = ""
    var filterOperator: FilterOperator = .contains
    var filterValue: String = ""
    var activeFilter: TableFilter?
    var filterSpec: TableFilterSpec = TableFilterSpec()
    var hiddenColumns: Set<String> = []
    var pinnedColumns: [String] = []
}

@MainActor
@Observable
final class AppState {
    var profiles: [ConnectionProfile] = []
    var activeProfile: ConnectionProfile?
    var activeConnection: (any DatabaseConnection)?
    var connectionsByDatabase: [String: any DatabaseConnection] = [:]
    var availableDatabases: [String] = []
    var activeDatabases: [String] = []
    var selectedSidebarDatabase: String?
    var objectsByDatabase: [String: [DatabaseObjectSummary]] = [:]
    var tableMetadataByDatabase: [String: [TableMetadataSummary]] = [:]
    var redisKeyCountsByDatabase: [String: Int64] = [:]
    var objects: [DatabaseObjectSummary] = []
    var cachedColumnsByTable: [String: [ColumnMetadata]] = [:]
    var cachedIndexesByTable: [String: [IndexMetadata]] = [:]
    var schemaRevision: Int = 0
    var history: [QueryHistoryItem] = []

    var tabs: [WorkspaceTabKind] = []
    var selectedTabID: UUID?
    var tableStructureNavigationRequest: TableStructureNavigationRequest?
    var sqlSessions: [UUID: SQLConsoleSession] = [:]
    var tableDataStates: [UUID: TableDataViewState] = [:]
    var pendingChangeCountsByTab: [UUID: Int] = [:]

    var sidebarSearchText: String = ""
    var language: AppLanguage = AppLanguage.loadPersisted()
    var isConnecting: Bool = false
    var isLoadingSchema: Bool = false
    var statusMessage: String?
    var errorMessage: String?

    var showConnectionSheet: Bool = false
    var showConnectionOrganizerSheet: Bool = false
    var showConnectionTransferSheet: Bool = false
    var showLogViewerSheet: Bool = false
    var showQuickOpenPalette: Bool = false
    var showAIAgentPanel: Bool = false
    var showCreateTableSheet: Bool = false
    var showDataImportSheet: Bool = false
    var showSchemaDiffSheet: Bool = false
    var showServerMonitorSheet: Bool = false
    var showAppearanceSheet: Bool = false
    var showAuditLogSheet: Bool = false
    var showDataMaskingSheet: Bool = false
    var showDatabaseDumpSheet: Bool = false
    var showRowUndoSheet: Bool = false
    var showSchemaLinterSheet: Bool = false
    var showVisualQueryBuilderSheet: Bool = false
    var showMCPSetupSheet: Bool = false
    var showChangeTicketsSheet: Bool = false
    var showDataDiffSheet: Bool = false
    var showSemanticGlossarySheet: Bool = false
    var mockDataTarget: MockDataTarget?
    var objectDefinitionTarget: ObjectDefinitionTarget?
    var editingProfile: ConnectionProfile?
    var draftConnectionGroupName: String?
    var dangerPrompt: PendingDangerPrompt?
    var initialSQLByConsoleID: [UUID: String] = [:]

    var maskingRules: [DataMaskingRule] = DataMaskingEngine.defaultRules
    var isMaskingEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "querix.masking_enabled") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "querix.masking_enabled")
    }()
    var maskQueryResultsForLLM: Bool = {
        if UserDefaults.standard.object(forKey: "querix.mask_llm_outbound") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "querix.mask_llm_outbound")
    }()
    var defaultQueryRowLimit: Int = {
        if UserDefaults.standard.object(forKey: "querix.default_row_limit") == nil {
            return 1000
        }
        return UserDefaults.standard.integer(forKey: "querix.default_row_limit")
    }()
    var enableAutoRowUndoBackup: Bool = {
        if UserDefaults.standard.object(forKey: "querix.auto_row_undo") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "querix.auto_row_undo")
    }()
    var auditEntries: [WriteAuditEntry] = []
    var rowUndoSnapshots: [RowUndoSnapshot] = []
    var changeTickets: [ChangeTicket] = []
    var sqlLocalHistory: [SQLLocalHistoryEntry] = []
    var semanticGlossary: [SemanticGlossaryEntry] = []
    var notebooks: [SQLNotebookDocument] = []
    var dashboardTiles: [DashboardTile] = []
    var workspaceScriptsFolderPath: String? = UserDefaults.standard.string(forKey: "querix.scripts_folder")

    var savedQueries: [SavedQuery] = []
    var workspaceSessions: [WorkspaceSessionSnapshot] = []
    var themeMode: AppThemeMode = AppThemeMode.loadPersisted()
    var gridDensity: GridRowDensity = GridRowDensity.loadPersisted()
    var defaultTablePageSize: Int = {
        let stored = UserDefaults.standard.integer(forKey: "querix.default_table_page_size")
        return [20, 50, 100, 200, 500, 1000].contains(stored) ? stored : 20
    }()
    var editorFontSize: Double = {
        let v = UserDefaults.standard.double(forKey: "querix.editor_font_size")
        return v >= 10 && v <= 24 ? v : 13
    }()
    var gridFontSize: Double = {
        let v = UserDefaults.standard.double(forKey: "querix.grid_font_size")
        return v >= 10 && v <= 20 ? v : 12
    }()

    var customConnectionGroups: [String] = UserDefaults.standard.stringArray(forKey: "querix.custom_connection_groups") ?? []
    var customConnectionTags: [String] = UserDefaults.standard.stringArray(forKey: "querix.custom_connection_tags") ?? []

    // AI Agent state
    var agentEngine: AgentEngine = AgentEngine.loadPersisted()
    var agentMode: AgentExecutionMode = .readOnlyExplore
    var agentMessages: [AgentChatMessage] = []
    var agentPinnedTables: [String] = []
    var isAgentRunning: Bool = false
    var agentLiveSteps: [AgentToolStep] = []
    var agentCurrentStepText: String?
    var agentStreamingText: String = ""
    private var agentTask: Task<Void, Never>?
    private var columnPreloadTask: Task<Void, Never>?
    private var tableStructureLoadsInFlight: Set<String> = []
    private let agentRunner = AgentRunner()
    private let codexAgentRunner = CodexAgentRunner()

    private let profileStore = ProfileStore()
    private let secretStore: any SecretStore = VaultSecretStore()
    private let aiConfigStore = AIConfigStore()
    let aiService = AIService()
    var aiConfig = AIConfiguration()
    private let sqliteDriver = SQLiteDriver()
    private let postgresDriver = PostgresDriver()
    private let mysqlDriver = MySQLDriver()
    private let redisDriver = RedisDriver()
    private let duckdbDriver = DuckDBDriver()
    private let clickhouseDriver = ClickHouseDriver()
    private let mongoDriver = MongoDriver()
    private var consoleCounter = 1

    init() {
        Task {
            await loadInitialData()
        }
    }

    var isReadOnlyEffective: Bool {
        activeProfile?.isReadOnly ?? false
    }

    func t(_ zh: String, _ en: String) -> String {
        language.t(zh, en)
    }

    func setLanguage(_ newLanguage: AppLanguage) {
        language = newLanguage
        AppLanguage.persist(newLanguage)
    }

    func setThemeMode(_ mode: AppThemeMode) {
        themeMode = mode
        AppThemeMode.persist(mode)
    }

    func setGridDensity(_ density: GridRowDensity) {
        gridDensity = density
        GridRowDensity.persist(density)
    }

    func setDefaultTablePageSize(_ size: Int) {
        let allowedSizes = [20, 50, 100, 200, 500, 1000]
        let resolvedSize = allowedSizes.contains(size) ? size : 20
        defaultTablePageSize = resolvedSize
        UserDefaults.standard.set(resolvedSize, forKey: "querix.default_table_page_size")
    }

    func setEditorFontSize(_ size: Double) {
        let clamped = min(24, max(10, size))
        editorFontSize = clamped
        UserDefaults.standard.set(clamped, forKey: "querix.editor_font_size")
    }

    func setGridFontSize(_ size: Double) {
        let clamped = min(20, max(10, size))
        gridFontSize = clamped
        UserDefaults.standard.set(clamped, forKey: "querix.grid_font_size")
    }

    var filteredTables: [DatabaseObjectSummary] {
        filterObjects(kind: .table)
    }

    var filteredViews: [DatabaseObjectSummary] {
        filterObjects(kind: .view)
    }

    var filteredIndexes: [DatabaseObjectSummary] {
        filterObjects(kind: .index)
    }

    var allKnownIdentifiers: [String] {
        var set = Set<String>()
        for obj in objects {
            set.insert(obj.name)
        }
        for cols in cachedColumnsByTable.values {
            for col in cols {
                set.insert(col.name)
            }
        }
        return set.sorted()
    }

    func filteredObjects(for database: String?, kind: TableObjectKind) -> [DatabaseObjectSummary] {
        let source: [DatabaseObjectSummary]
        if let database {
            source = objectsByDatabase[database] ?? []
        } else {
            source = objects
        }
        let base = source.filter { $0.kind == kind }
        let query = sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(query) }
    }

    private func filterObjects(kind: TableObjectKind) -> [DatabaseObjectSummary] {
        filteredObjects(for: nil, kind: kind)
    }

    func connection(for database: String?) -> (any DatabaseConnection)? {
        guard let profile = activeProfile else { return nil }
        if profile.kind == .postgresql, let database, let specific = connectionsByDatabase[database] {
            return specific
        }
        return activeConnection
    }

    func loadInitialData() async {
        AppLogger.shared.info("AppState", "Launching Querix; loading saved profiles and AI config")
        aiConfig = await aiConfigStore.load()
        do {
            profiles = try await profileStore.loadProfiles()
            history = try await profileStore.loadHistory()
            savedQueries = try await profileStore.loadSavedQueries()
            workspaceSessions = try await profileStore.loadWorkspaceSessions()
            maskingRules = try await profileStore.loadMaskingRules()
            auditEntries = await profileStore.loadAuditEntries(limit: 500)
            rowUndoSnapshots = (try? await profileStore.loadUndoSnapshots()) ?? []
            changeTickets = (try? await profileStore.loadChangeTickets()) ?? []
            sqlLocalHistory = (try? await profileStore.loadSQLLocalHistory()) ?? []
            semanticGlossary = (try? await profileStore.loadSemanticGlossary()) ?? []
            notebooks = (try? await profileStore.loadNotebooks()) ?? []
            dashboardTiles = (try? await profileStore.loadDashboardTiles()) ?? []
        } catch {
            AppLogger.shared.error("AppState", "Failed to load initial data: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func setMaskQueryResultsForLLM(_ enabled: Bool) {
        maskQueryResultsForLLM = enabled
        UserDefaults.standard.set(enabled, forKey: "querix.mask_llm_outbound")
    }

    func setDefaultQueryRowLimit(_ limit: Int) {
        defaultQueryRowLimit = max(0, limit)
        UserDefaults.standard.set(defaultQueryRowLimit, forKey: "querix.default_row_limit")
    }

    func setEnableAutoRowUndoBackup(_ enabled: Bool) {
        enableAutoRowUndoBackup = enabled
        UserDefaults.standard.set(enabled, forKey: "querix.auto_row_undo")
    }

    func setWorkspaceScriptsFolder(_ path: String?) {
        workspaceScriptsFolderPath = path
        if let path {
            UserDefaults.standard.set(path, forKey: "querix.scripts_folder")
        } else {
            UserDefaults.standard.removeObject(forKey: "querix.scripts_folder")
        }
    }

    func recordSQLLocalHistory(consoleID: UUID, sqlText: String, label: String = "Snapshot") async {
        let trimmed = sqlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let latest = sqlLocalHistory.first(where: { $0.consoleID == consoleID }),
           latest.sqlText == sqlText {
            return
        }
        let entry = SQLLocalHistoryEntry(
            consoleID: consoleID,
            connectionID: activeProfile?.id,
            sqlText: sqlText,
            label: label
        )
        sqlLocalHistory.insert(entry, at: 0)
        if sqlLocalHistory.count > 500 {
            sqlLocalHistory = Array(sqlLocalHistory.prefix(500))
        }
        try? await profileStore.saveSQLLocalHistory(sqlLocalHistory)
    }

    func captureUndoBackupIfNeeded(database: String?, sql: String) async {
        guard enableAutoRowUndoBackup,
              let profile = activeProfile,
              let conn = connection(for: database) else {
            return
        }
        if let snapshot = await RowUndoBackupEngine.captureSnapshotIfApplicable(
            connection: conn,
            connectionID: profile.id,
            connectionName: profile.name,
            database: database,
            sql: sql
        ) {
            rowUndoSnapshots.insert(snapshot, at: 0)
            if rowUndoSnapshots.count > 100 {
                rowUndoSnapshots = Array(rowUndoSnapshots.prefix(100))
            }
            try? await profileStore.saveUndoSnapshots(rowUndoSnapshots)
        }
    }

    func saveChangeTicket(_ ticket: ChangeTicket) async {
        changeTickets.insert(ticket, at: 0)
        if changeTickets.count > 100 {
            changeTickets = Array(changeTickets.prefix(100))
        }
        try? await profileStore.saveChangeTickets(changeTickets)
    }

    /// Zero-dependency instant query support when dropping `.csv`, `.json`, `.jsonl`, `.sqlite`, `.duckdb`, `.parquet` files!
    func handleDroppedDataFiles(_ urls: [URL]) async {
        guard let url = urls.first else { return }
        let ext = url.pathExtension.lowercased()
        if ["sqlite", "sqlite3", "db"].contains(ext) {
            let p = ConnectionProfile(name: url.lastPathComponent, kind: .sqlite, filePath: url.path, groupName: "Dropped Files")
            await saveProfile(p, password: nil)
            await connect(to: p)
            return
        }
        if ["duckdb", "ddb", "parquet"].contains(ext) {
            let p = ConnectionProfile(name: url.lastPathComponent, kind: .duckdb, filePath: url.path, groupName: "Dropped Files")
            await saveProfile(p, password: nil)
            await connect(to: p)
            return
        }
        if ["csv", "tsv", "json", "jsonl"].contains(ext) {
            do {
                let rawData = try Data(contentsOf: url)
                let parsed: ParsedImportDataset
                if ext == "json" || ext == "jsonl" {
                    parsed = try CSVJSONImporter.parseJSON(rawData)
                } else {
                    let rawStr = String(data: rawData, encoding: .utf8) ?? ""
                    parsed = try CSVJSONImporter.parseCSV(rawStr)
                }
                let tableName = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "[^A-Za-z0-9_]", with: "_", options: .regularExpression)
                let resolvedTable = tableName.isEmpty ? "imported_data" : tableName

                let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                let dir = appSupport.appendingPathComponent("Querix/DroppedFiles", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dbURL = dir.appendingPathComponent("\(resolvedTable)_\(Int(Date().timeIntervalSince1970)).sqlite")

                let profile = ConnectionProfile(
                    name: "File: \(url.lastPathComponent)",
                    kind: .sqlite,
                    environment: .development,
                    filePath: dbURL.path,
                    groupName: "Dropped Files"
                )
                let conn = try await sqliteDriver.connect(profile: profile, password: nil)
                let drafts = parsed.columns.map { col in
                    TableColumnDraft(name: col, dataType: "TEXT")
                }
                let createSQL = try TableCreateSQLBuilder.buildCreateTableSQL(
                    table: resolvedTable,
                    columns: drafts,
                    dialect: conn.dialect,
                    kind: .sqlite
                )
                let inserts = try CSVJSONImporter.buildInsertStatements(
                    table: resolvedTable,
                    targetColumns: parsed.columns,
                    rows: parsed.rows,
                    dialect: conn.dialect,
                    batchSize: 200
                )
                _ = try await conn.executeBatch(statements: [createSQL] + inserts, inTransaction: true)
                await conn.close()

                await saveProfile(profile, password: nil)
                await connect(to: profile)
                openTableData(resolvedTable, database: "main")
                statusMessage = t("已导入文件 \(url.lastPathComponent)（\(parsed.rows.count) 行）并直接打开查询", "Loaded \(url.lastPathComponent) (\(parsed.rows.count) rows) for instant SQL query")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func setMaskingEnabled(_ enabled: Bool) {
        isMaskingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "querix.masking_enabled")
    }

    func saveMaskingRules(_ rules: [DataMaskingRule]) async {
        maskingRules = rules
        try? await profileStore.saveMaskingRules(rules)
        statusMessage = t("已保存数据脱敏规则", "Saved data masking rules")
    }

    func applyMaskingIfNeeded(_ result: QueryResult) -> QueryResult {
        guard isMaskingEnabled else { return result }
        return DataMaskingEngine.mask(result: result, rules: maskingRules)
    }

    func searchHistory(query: String, onlyFailed: Bool = false, minDurationMs: Double? = nil) async -> [QueryHistoryItem] {
        await profileStore.searchHistory(
            query: query.isEmpty ? nil : query,
            connectionID: nil,
            onlyFailed: onlyFailed,
            minDurationMs: minDurationMs,
            limit: 500
        )
    }

    func recordWriteAudit(database: String?, sql: String, affectedRows: Int?, succeeded: Bool, errorMessage: String?) async {
        guard let profile = activeProfile else { return }
        let entry = WriteAuditEntry(
            connectionID: profile.id,
            connectionName: profile.name,
            environment: profile.environment,
            database: database,
            sql: sql,
            affectedRows: affectedRows,
            succeeded: succeeded,
            errorMessage: errorMessage
        )
        auditEntries.insert(entry, at: 0)
        if auditEntries.count > 1000 {
            auditEntries = Array(auditEntries.prefix(1000))
        }
        try? await profileStore.appendAuditEntry(entry)
    }

    func refreshAuditLog(search: String? = nil) async {
        auditEntries = await profileStore.loadAuditEntries(searchQuery: search, limit: 500)
    }

    func openSavedConnectionForMigration(_ profile: ConnectionProfile) async throws -> any DatabaseConnection {
        let password = savedPassword(for: profile)
        let sshSecret = savedSSHSecret(for: profile)
        return try await makeDriver(for: profile.kind).connect(profile: profile, password: password, sshSecret: sshSecret)
    }

    func savedSSHSecret(for profile: ConnectionProfile) -> String? {
        try? secretStore.getSecret(forKey: "ssh:\(profile.id.uuidString)")
    }

    func saveProfile(_ profile: ConnectionProfile, password: String?, sshSecret: String? = nil) async {
        var normalized = profile
        normalized.groupName = ConnectionProfile.normalizeGroupName(profile.groupName)
        normalized.tags = ConnectionProfile.normalizeTags(profile.tags)
        normalized.updatedAt = Date()

        if let idx = profiles.firstIndex(where: { $0.id == normalized.id }) {
            profiles[idx] = normalized
        } else {
            profiles.append(normalized)
        }
        if activeProfile?.id == normalized.id {
            activeProfile = normalized
        }
        if let g = normalized.groupName {
            registerCustomGroupIfNeeded(g)
        }
        for tag in normalized.tags {
            registerCustomTagIfNeeded(tag)
        }

        if let password, !password.isEmpty {
            try? secretStore.setSecret(password, forKey: normalized.id.uuidString)
        }
        if let sshSecret {
            let trimmed = sshSecret.trimmingCharacters(in: .newlines)
            if trimmed.isEmpty {
                try? secretStore.deleteSecret(forKey: "ssh:\(normalized.id.uuidString)")
            } else {
                try? secretStore.setSecret(trimmed, forKey: "ssh:\(normalized.id.uuidString)")
            }
        }

        await persistProfiles()
    }

    func loadAIApiKey(for profileID: UUID? = nil) -> String? {
        let targetID = profileID ?? aiConfig.selectedProfileID
        if let targetID,
           let scoped = try? secretStore.getSecret(forKey: "ai.profile.\(targetID.uuidString)"),
           !scoped.isEmpty {
            return scoped
        }
        return try? secretStore.getSecret(forKey: "ai.api_key")
    }

    func savedPassword(for profile: ConnectionProfile) -> String? {
        try? secretStore.getSecret(forKey: profile.id.uuidString)
    }

    func saveAIConfiguration(_ config: AIConfiguration, apiKey: String) async {
        aiConfig = config
        do {
            try await aiConfigStore.save(config)
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeID = config.activeProfile.id
            if trimmedKey.isEmpty {
                try? secretStore.deleteSecret(forKey: "ai.profile.\(activeID.uuidString)")
                try? secretStore.deleteSecret(forKey: "ai.api_key")
            } else {
                try? secretStore.setSecret(trimmedKey, forKey: "ai.profile.\(activeID.uuidString)")
                try? secretStore.setSecret(trimmedKey, forKey: "ai.api_key")
            }
        } catch {
            AppLogger.shared.error("AppState", "saveAIConfiguration failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func saveAIModelProfile(_ profile: AIModelProfile, apiKey: String, select: Bool = true) async {
        var updated = aiConfig
        updated.upsertProfile(profile, select: select)
        aiConfig = updated
        do {
            try await aiConfigStore.save(updated)
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let secretKey = "ai.profile.\(profile.id.uuidString)"
            if trimmedKey.isEmpty {
                try? secretStore.deleteSecret(forKey: secretKey)
            } else {
                try? secretStore.setSecret(trimmedKey, forKey: secretKey)
            }
            statusMessage = "Saved AI model '\(profile.name)'"
        } catch {
            AppLogger.shared.error("AppState", "saveAIModelProfile failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func selectAIModelProfile(_ id: UUID) async {
        var updated = aiConfig
        updated.selectProfile(id)
        aiConfig = updated
        do {
            try await aiConfigStore.save(updated)
            statusMessage = "Switched AI model to '\(updated.activeProfile.model)'"
        } catch {
            AppLogger.shared.error("AppState", "selectAIModelProfile failed: \(error.localizedDescription)")
        }
    }

    func deleteAIModelProfile(_ id: UUID) async {
        var updated = aiConfig
        updated.deleteProfile(id)
        aiConfig = updated
        try? secretStore.deleteSecret(forKey: "ai.profile.\(id.uuidString)")
        do {
            try await aiConfigStore.save(updated)
        } catch {
            AppLogger.shared.error("AppState", "deleteAIModelProfile failed: \(error.localizedDescription)")
        }
    }

    func deleteProfile(_ profile: ConnectionProfile) async {
        if activeProfile?.id == profile.id {
            await disconnect()
        }
        profiles.removeAll { $0.id == profile.id }
        try? secretStore.deleteSecret(forKey: profile.id.uuidString)
        try? secretStore.deleteSecret(forKey: "ssh:\(profile.id.uuidString)")
        await persistProfiles()
    }

    func duplicateProfile(_ profile: ConnectionProfile) async {
        let now = Date()
        let copy = ConnectionProfile(
            id: UUID(),
            name: "\(profile.name) Copy",
            kind: profile.kind,
            environment: profile.environment,
            isReadOnly: profile.isReadOnly,
            filePath: profile.filePath,
            host: profile.host,
            port: profile.port,
            databaseName: profile.databaseName,
            selectedDatabases: profile.selectedDatabases,
            username: profile.username,
            useSSL: profile.useSSL,
            sshTunnel: profile.sshTunnel,
            groupName: profile.groupName,
            tags: profile.tags,
            createdAt: now,
            updatedAt: now
        )
        let password = savedPassword(for: profile)
        let sshSecret = savedSSHSecret(for: profile)
        await saveProfile(copy, password: password, sshSecret: sshSecret)
        statusMessage = t("已复制连接 '\(profile.name)'", "Duplicated connection '\(profile.name)'")
    }

    // MARK: - Connection Groups & Tags

    var allConnectionGroups: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        let candidates = customConnectionGroups + profiles.compactMap(\.groupName)
        for raw in candidates {
            guard let normalized = ConnectionProfile.normalizeGroupName(raw) else { continue }
            if seen.insert(normalized.lowercased()).inserted {
                result.append(normalized)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var allConnectionTags: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        let candidates = customConnectionTags + profiles.flatMap(\.tags)
        for tag in ConnectionProfile.normalizeTags(candidates) {
            if seen.insert(tag.lowercased()).inserted {
                result.append(tag)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func openNewConnection(inGroup groupName: String? = nil) {
        editingProfile = nil
        draftConnectionGroupName = ConnectionProfile.normalizeGroupName(groupName)
        showConnectionSheet = true
    }

    func createGroup(_ name: String) {
        guard let normalized = ConnectionProfile.normalizeGroupName(name) else { return }
        registerCustomGroupIfNeeded(normalized)
        statusMessage = t("已创建分组 '\(normalized)'", "Created group '\(normalized)'")
    }

    func renameGroup(from oldName: String, to newName: String) async {
        guard let target = ConnectionProfile.normalizeGroupName(newName) else { return }
        var changed = false
        for i in profiles.indices {
            if profiles[i].groupName?.caseInsensitiveCompare(oldName) == .orderedSame {
                profiles[i].groupName = target
                profiles[i].updatedAt = Date()
                if activeProfile?.id == profiles[i].id {
                    activeProfile = profiles[i]
                }
                changed = true
            }
        }
        customConnectionGroups.removeAll { $0.caseInsensitiveCompare(oldName) == .orderedSame }
        registerCustomGroupIfNeeded(target)
        if changed {
            await persistProfiles()
        }
        statusMessage = t("已将分组重命名为 '\(target)'", "Renamed group to '\(target)'")
    }

    func deleteGroup(_ groupName: String) async {
        var changed = false
        for i in profiles.indices {
            if profiles[i].groupName?.caseInsensitiveCompare(groupName) == .orderedSame {
                profiles[i].groupName = nil
                profiles[i].updatedAt = Date()
                if activeProfile?.id == profiles[i].id {
                    activeProfile = profiles[i]
                }
                changed = true
            }
        }
        customConnectionGroups.removeAll { $0.caseInsensitiveCompare(groupName) == .orderedSame }
        UserDefaults.standard.set(customConnectionGroups, forKey: "querix.custom_connection_groups")
        if changed {
            await persistProfiles()
        }
        statusMessage = t("已解散分组 '\(groupName)'（连接已保留）", "Ungrouped '\(groupName)' (connections kept)")
    }

    func assignGroup(_ groupName: String?, to profileID: UUID) async {
        guard let idx = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        let normalized = ConnectionProfile.normalizeGroupName(groupName)
        profiles[idx].groupName = normalized
        profiles[idx].updatedAt = Date()
        if activeProfile?.id == profiles[idx].id {
            activeProfile = profiles[idx]
        }
        if let normalized {
            registerCustomGroupIfNeeded(normalized)
        }
        await persistProfiles()
    }

    func createTag(_ tag: String) {
        guard let normalized = ConnectionProfile.normalizeTags([tag]).first else { return }
        registerCustomTagIfNeeded(normalized)
        statusMessage = t("已创建标签 #\(normalized)", "Created tag #\(normalized)")
    }

    func toggleTag(_ tag: String, on profileID: UUID) async {
        guard let idx = profiles.firstIndex(where: { $0.id == profileID }),
              let normalized = ConnectionProfile.normalizeTags([tag]).first else { return }
        var tags = profiles[idx].tags
        if let existing = tags.firstIndex(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
            tags.remove(at: existing)
        } else {
            tags.append(normalized)
            registerCustomTagIfNeeded(normalized)
        }
        profiles[idx].tags = ConnectionProfile.normalizeTags(tags)
        profiles[idx].updatedAt = Date()
        if activeProfile?.id == profiles[idx].id {
            activeProfile = profiles[idx]
        }
        await persistProfiles()
    }

    func renameTag(from oldTag: String, to newTag: String) async {
        guard let target = ConnectionProfile.normalizeTags([newTag]).first else { return }
        var changed = false
        for i in profiles.indices {
            if profiles[i].tags.contains(where: { $0.caseInsensitiveCompare(oldTag) == .orderedSame }) {
                profiles[i].tags = ConnectionProfile.normalizeTags(
                    profiles[i].tags.map { $0.caseInsensitiveCompare(oldTag) == .orderedSame ? target : $0 }
                )
                profiles[i].updatedAt = Date()
                if activeProfile?.id == profiles[i].id {
                    activeProfile = profiles[i]
                }
                changed = true
            }
        }
        customConnectionTags.removeAll { $0.caseInsensitiveCompare(oldTag) == .orderedSame }
        registerCustomTagIfNeeded(target)
        if changed {
            await persistProfiles()
        }
        statusMessage = t("已将标签重命名为 #\(target)", "Renamed tag to #\(target)")
    }

    func deleteTagEverywhere(_ tag: String) async {
        var changed = false
        for i in profiles.indices {
            let before = profiles[i].tags.count
            profiles[i].tags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
            if profiles[i].tags.count != before {
                profiles[i].updatedAt = Date()
                if activeProfile?.id == profiles[i].id {
                    activeProfile = profiles[i]
                }
                changed = true
            }
        }
        customConnectionTags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        UserDefaults.standard.set(customConnectionTags, forKey: "querix.custom_connection_tags")
        if changed {
            await persistProfiles()
        }
        statusMessage = t("已移除标签 #\(tag)", "Removed tag #\(tag)")
    }

    private func registerCustomGroupIfNeeded(_ groupName: String) {
        if !customConnectionGroups.contains(where: { $0.caseInsensitiveCompare(groupName) == .orderedSame }) {
            customConnectionGroups.append(groupName)
            UserDefaults.standard.set(customConnectionGroups, forKey: "querix.custom_connection_groups")
        }
    }

    private func registerCustomTagIfNeeded(_ tag: String) {
        if !customConnectionTags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            customConnectionTags.append(tag)
            UserDefaults.standard.set(customConnectionTags, forKey: "querix.custom_connection_tags")
        }
    }

    private func persistProfiles() async {
        do {
            try await profileStore.saveProfiles(profiles)
        } catch {
            AppLogger.shared.error("AppState", "saveProfiles failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func testConnection(profile: ConnectionProfile, password: String?, sshSecret: String? = nil) async -> Result<Void, Error> {
        do {
            let resolvedSSH = sshSecret ?? savedSSHSecret(for: profile)
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password, sshSecret: resolvedSSH)
            try await conn.testConnection()
            await conn.close()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func fetchDatabases(profile: ConnectionProfile, password: String?, sshSecret: String? = nil) async -> Result<[String], Error> {
        do {
            let resolvedSSH = sshSecret ?? savedSSHSecret(for: profile)
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password, sshSecret: resolvedSSH)
            let databases = try await conn.listDatabases()
            await conn.close()
            return .success(databases)
        } catch {
            return .failure(error)
        }
    }

    func connect(to profile: ConnectionProfile) async {
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }

        await disconnect()
        AppLogger.shared.info("AppState", "Connecting to '\(profile.name)' (\(profile.kind.displayName): \(profile.subtitle))")

        do {
            let password = try? secretStore.getSecret(forKey: profile.id.uuidString)
            let sshSecret = savedSSHSecret(for: profile)
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password, sshSecret: sshSecret)
            try await conn.testConnection()

            activeProfile = profile
            activeConnection = conn
            if profile.kind == .postgresql, let primaryDB = profile.effectiveDatabases.first {
                connectionsByDatabase[primaryDB] = conn
            }

            do {
                availableDatabases = try await conn.listDatabases()
            } catch {
                AppLogger.shared.warning("AppState", "listDatabases skipped: \(error.localizedDescription)")
                availableDatabases = []
            }

            if profile.kind.isFileBased {
                activeDatabases = ["main"]
            } else if !profile.effectiveDatabases.isEmpty {
                activeDatabases = profile.effectiveDatabases
            } else {
                let userDBs = availableDatabases.filter {
                    !["information_schema", "mysql", "performance_schema", "sys", "template0", "template1"].contains($0.lowercased())
                }
                if let firstDB = userDBs.first ?? availableDatabases.first {
                    activeDatabases = [firstDB]
                } else {
                    activeDatabases = []
                }
            }

            selectedSidebarDatabase = activeDatabases.first
            statusMessage = t("已连接：\(profile.name)", "Connected to \(profile.name)")
            AppLogger.shared.info("AppState", "Connected to '\(profile.name)' with active DBs: \(activeDatabases)")

            // Restore open workspace tabs if available; otherwise open the right starter view.
            let restoredSession = tabs.isEmpty && restoreWorkspaceSession(for: profile.id)
            if profile.kind == .redis {
                // Redis has keys, not relational tables. Show its browser immediately and
                // fetch exact database counts in the background instead of scanning every DB.
                openRedisBrowser()
                Task { [weak self] in
                    await self?.refreshRedisKeyCounts()
                }
            } else {
                await refreshSchema()
                if tabs.isEmpty && !restoredSession {
                    openNewSQLConsole(database: activeDatabases.first)
                    openTableMetadataList()
                }
            }

            // Restore persisted AI Agent conversation for this connection after the main
            // Redis browser is already available.
            agentMessages = await aiConfigStore.loadAgentMessages(connectionID: profile.id)
        } catch {
            AppLogger.shared.error("AppState", "Connect failed for '\(profile.name)': \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func toggleReadOnlyForActiveConnection() async {
        guard var profile = activeProfile else { return }
        profile.isReadOnly.toggle()
        profile.updatedAt = Date()
        await saveProfile(profile, password: nil)
        await connect(to: profile)
    }

    func disconnect() async {
        await saveCurrentWorkspaceSession()
        await persistActiveAgentChat()

        var closedObjects: Set<ObjectIdentifier> = []
        if let conn = activeConnection {
            closedObjects.insert(ObjectIdentifier(conn as AnyObject))
            await conn.close()
        }
        for conn in connectionsByDatabase.values {
            let oid = ObjectIdentifier(conn as AnyObject)
            if !closedObjects.contains(oid) {
                closedObjects.insert(oid)
                await conn.close()
            }
        }
        connectionsByDatabase = [:]
        activeConnection = nil
        activeProfile = nil
        availableDatabases = []
        activeDatabases = []
        selectedSidebarDatabase = nil
        objectsByDatabase = [:]
        tableMetadataByDatabase = [:]
        redisKeyCountsByDatabase = [:]
        objects = []
        cachedColumnsByTable = [:]
        cachedIndexesByTable = [:]
        tableStructureLoadsInFlight.removeAll()
        tabs = []
        selectedTabID = nil
        tableStructureNavigationRequest = nil
        sqlSessions = [:]
        tableDataStates = [:]
        pendingChangeCountsByTab = [:]
        columnPreloadTask?.cancel()
        columnPreloadTask = nil
        stopAgentRun()
        agentMessages = []
        schemaRevision &+= 1
    }

    func toggleMountedDatabase(_ databaseName: String) async {
        guard var profile = activeProfile else { return }
        if let idx = activeDatabases.firstIndex(of: databaseName) {
            activeDatabases.remove(at: idx)
            objectsByDatabase.removeValue(forKey: databaseName)
            tableMetadataByDatabase.removeValue(forKey: databaseName)
            if selectedSidebarDatabase == databaseName {
                selectedSidebarDatabase = activeDatabases.first
            }
            if profile.kind == .postgresql, let conn = connectionsByDatabase.removeValue(forKey: databaseName) {
                if let active = activeConnection, ObjectIdentifier(active as AnyObject) != ObjectIdentifier(conn as AnyObject) {
                    await conn.close()
                }
            }
        } else {
            activeDatabases.append(databaseName)
            if selectedSidebarDatabase == nil {
                selectedSidebarDatabase = databaseName
            }
        }
        profile.selectedDatabases = activeDatabases
        profile.databaseName = activeDatabases.first
        profile.updatedAt = Date()
        activeProfile = profile
        await saveProfile(profile, password: nil)
        await refreshSchema()
    }

    func refreshSchema() async {
        guard let primaryConn = activeConnection, let profile = activeProfile else { return }
        if profile.kind == .redis {
            await refreshRedisKeyCounts()
            return
        }
        columnPreloadTask?.cancel()
        cachedIndexesByTable = [:]
        isLoadingSchema = true
        defer { isLoadingSchema = false }

        do {
            if profile.kind.isFileBased {
                let fetched = try await primaryConn.listObjects(database: nil)
                let meta = (try? await primaryConn.listTableMetadata(database: "main")) ?? []
                objectsByDatabase = ["main": fetched]
                objects = fetched
                tableMetadataByDatabase = ["main": meta]
                schemaRevision &+= 1
                cachedColumnsByTable = (try? await primaryConn.listAllColumns(database: nil)) ?? [:]
                schemaRevision &+= 1
                return
            }

            let targetDBs = activeDatabases.isEmpty ? (profile.effectiveDatabases.isEmpty ? [] : profile.effectiveDatabases) : activeDatabases
            var mergedObjects: [DatabaseObjectSummary] = []
            var newByDB: [String: [DatabaseObjectSummary]] = [:]
            var newMetadataByDB: [String: [TableMetadataSummary]] = [:]
            let password = try? secretStore.getSecret(forKey: profile.id.uuidString)

            var perDBConnections: [(db: String, conn: any DatabaseConnection)] = []
            perDBConnections.reserveCapacity(targetDBs.count)
            for db in targetDBs {
                if profile.kind == .postgresql {
                    if let existing = connectionsByDatabase[db] {
                        perDBConnections.append((db, existing))
                    } else if profile.databaseName == db {
                        connectionsByDatabase[db] = primaryConn
                        perDBConnections.append((db, primaryConn))
                    } else {
                        var subProfile = profile
                        subProfile.databaseName = db
                        subProfile.selectedDatabases = [db]
                        let opened = try await postgresDriver.connect(profile: subProfile, password: password)
                        connectionsByDatabase[db] = opened
                        perDBConnections.append((db, opened))
                    }
                } else {
                    perDBConnections.append((db, primaryConn))
                }
            }

            if profile.kind == .postgresql && perDBConnections.count > 1 {
                let results = try await withThrowingTaskGroup(
                    of: (String, [DatabaseObjectSummary], [TableMetadataSummary]).self
                ) { group in
                    for (db, dbConn) in perDBConnections {
                        group.addTask {
                            async let objsTask = dbConn.listObjects(database: db)
                            async let metaTask = try? dbConn.listTableMetadata(database: db)
                            let objs = try await objsTask
                            let meta = await metaTask ?? []
                            return (db, objs, meta)
                        }
                    }
                    var collected: [(String, [DatabaseObjectSummary], [TableMetadataSummary])] = []
                    for try await entry in group {
                        collected.append(entry)
                    }
                    return collected
                }
                for (db, dbObjects, meta) in results {
                    newByDB[db] = dbObjects
                    mergedObjects.append(contentsOf: dbObjects)
                    newMetadataByDB[db] = meta
                }
            } else {
                for (db, dbConn) in perDBConnections {
                    let dbObjects = try await dbConn.listObjects(database: db)
                    newByDB[db] = dbObjects
                    mergedObjects.append(contentsOf: dbObjects)
                    if let meta = try? await dbConn.listTableMetadata(database: db) {
                        newMetadataByDB[db] = meta
                    }
                }
            }

            objectsByDatabase = newByDB
            tableMetadataByDatabase = newMetadataByDB
            objects = mergedObjects
            schemaRevision &+= 1

            // Hydrate column autocomplete & sidebar column tree in background so UI never stalls.
            let connectionsSnapshot = perDBConnections
            let multiDB = targetDBs.count > 1
            columnPreloadTask = Task { [weak self] in
                var newColumnCache: [String: [ColumnMetadata]] = [:]
                for (db, dbConn) in connectionsSnapshot {
                    if Task.isCancelled { return }
                    if let colsMap = try? await dbConn.listAllColumns(database: db) {
                        for (tbl, cols) in colsMap {
                            newColumnCache[tbl] = cols
                            if multiDB {
                                newColumnCache["\(db).\(tbl)"] = cols
                            }
                        }
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.cachedColumnsByTable = newColumnCache
                self.schemaRevision &+= 1
            }
        } catch {
            AppLogger.shared.error("AppState", "refreshSchema failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    private func refreshRedisKeyCounts() async {
        guard let connection = activeConnection, let profile = activeProfile, profile.kind == .redis else { return }
        let profileID = profile.id
        var counts: [String: Int64] = [:]
        for database in activeDatabases {
            guard activeProfile?.id == profileID else { return }
            if let result = try? await connection.execute(sql: "DBSIZE", database: database),
               let count = result.rows.first?.first?.int64Value {
                counts[database] = count
            }
        }
        guard activeProfile?.id == profileID else { return }
        redisKeyCountsByDatabase = counts
        schemaRevision &+= 1
    }

    func tableMetadata(for database: String?) -> [TableMetadataSummary] {
        if let database {
            return tableMetadataByDatabase[database] ?? []
        }
        return activeDatabases.flatMap { tableMetadataByDatabase[$0] ?? [] }
    }

    func cachedColumns(database: String?, table: String) -> [ColumnMetadata]? {
        if let database, let scoped = cachedColumnsByTable["\(database).\(table)"] {
            return scoped
        }
        return cachedColumnsByTable[table]
    }

    func cachedIndexes(database: String?, table: String) -> [IndexMetadata]? {
        if let database, let scoped = cachedIndexesByTable["\(database).\(table)"] {
            return scoped
        }
        return cachedIndexesByTable[table]
    }

    func loadColumnsIfNeeded(database: String?, table: String) async -> [ColumnMetadata] {
        let existingColumns = cachedColumns(database: database, table: table)
        let existingIndexes = cachedIndexes(database: database, table: table)
        if let existingColumns, existingIndexes != nil {
            return existingColumns
        }
        let loadKey = database.map { "db:\($0):table:\(table)" } ?? "table:\(table)"
        guard !tableStructureLoadsInFlight.contains(loadKey) else { return existingColumns ?? [] }
        guard let conn = connection(for: database) else { return [] }
        tableStructureLoadsInFlight.insert(loadKey)
        defer { tableStructureLoadsInFlight.remove(loadKey) }
        if let desc = try? await conn.describeTable(database: database, table: table) {
            if let database {
                cachedColumnsByTable["\(database).\(table)"] = desc.columns
                cachedIndexesByTable["\(database).\(table)"] = desc.indexes
            }
            cachedColumnsByTable[table] = desc.columns
            cachedIndexesByTable[table] = desc.indexes
            schemaRevision &+= 1
            return desc.columns
        }
        return existingColumns ?? []
    }

    func refreshTableMetadata(for database: String?) async {
        guard let profile = activeProfile else { return }
        if profile.kind.isFileBased {
            guard let conn = activeConnection else { return }
            if let meta = try? await conn.listTableMetadata(database: "main") {
                tableMetadataByDatabase["main"] = meta
            }
            return
        }
        let targets = database.map { [$0] } ?? activeDatabases
        for db in targets {
            guard let conn = connection(for: db) else { continue }
            do {
                let meta = try await conn.listTableMetadata(database: db)
                tableMetadataByDatabase[db] = meta
            } catch {
                AppLogger.shared.error("AppState", "refreshTableMetadata failed for '\(db)': \(error.localizedDescription)")
                errorMessage = error.localizedDescription
            }
        }
    }

    func openTableMetadataList(database: String? = nil) {
        if let database {
            selectedSidebarDatabase = database
        } else if selectedSidebarDatabase == nil {
            selectedSidebarDatabase = activeDatabases.first
        }
        if let existing = tabs.first(where: {
            if case .tableMetadata = $0 { return true }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableMetadata(id: UUID(), database: nil)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openTableData(_ tableName: String, database: String? = nil, initialFilter: TableFilter? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        if initialFilter == nil, let existing = tabs.first(where: {
            if case .tableData(_, let db, let name) = $0 {
                return name == tableName && db == resolvedDB
            }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let id = UUID()
        if let initialFilter {
            var state = TableDataViewState(pageSize: defaultTablePageSize)
            state.filterColumn = initialFilter.column
            state.filterOperator = initialFilter.op
            state.filterValue = initialFilter.value
            state.activeFilter = initialFilter
            state.filterSpec = TableFilterSpec(legacyFilter: initialFilter)
            tableDataStates[id] = state
        }
        let tab = WorkspaceTabKind.tableData(id: id, database: resolvedDB, tableName: tableName)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openTableStructure(
        _ tableName: String,
        database: String? = nil,
        section: TableStructureSection? = nil
    ) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        let tabID: UUID
        if let existing = tabs.first(where: {
            if case .tableStructure(_, let db, let name) = $0 {
                return name == tableName && db == resolvedDB
            }
            return false
        }) {
            tabID = existing.id
        } else {
            let tab = WorkspaceTabKind.tableStructure(id: UUID(), database: resolvedDB, tableName: tableName)
            tabs.append(tab)
            tabID = tab.id
        }
        selectedTabID = tabID
        if let section {
            tableStructureNavigationRequest = TableStructureNavigationRequest(id: UUID(), tabID: tabID, section: section)
        }
    }

    func openNewSQLConsole(database: String? = nil, initialTitle: String? = nil, initialSQL: String? = nil) {
        let id = UUID()
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        let title = initialTitle ?? "Query \(consoleCounter)"
        consoleCounter += 1
        if let initialSQL {
            initialSQLByConsoleID[id] = initialSQL
        }
        let tab = WorkspaceTabKind.sqlConsole(id: id, database: resolvedDB, title: title)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func closeSelectedTab() {
        guard let selectedTabID else { return }
        closeTab(selectedTabID)
    }

    func openERDiagram(database: String? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        if let existing = tabs.first(where: {
            if case .erDiagram(_, let db) = $0 { return db == resolvedDB }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.erDiagram(id: UUID(), database: resolvedDB)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openNewNotebook(database: String? = nil, initialSQL: String? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        let count = notebooks.count + 1
        var cells = [
            SQLNotebookCell(
                kind: .markdown,
                title: t("排查背景与结论", "Runbook Context & Conclusions"),
                content: t("## 排查说明\n记录当前问题背景、指标观察及验证步骤。", "## Investigation Notes\nCapture hypotheses, queries, and findings.")
            )
        ]
        cells.append(
            SQLNotebookCell(
                kind: .sql,
                title: t("查询步骤 1", "Query Step 1"),
                content: initialSQL ?? "SELECT 1 AS status;"
            )
        )
        let doc = SQLNotebookDocument(
            connectionID: activeProfile?.id,
            title: t("Runbook #\(count)", "Runbook #\(count)"),
            database: resolvedDB,
            cells: cells
        )
        notebooks.insert(doc, at: 0)
        Task { try? await profileStore.saveNotebooks(notebooks) }
        openNotebook(doc)
    }

    func openNotebook(_ doc: SQLNotebookDocument) {
        if let existing = tabs.first(where: {
            if case .notebook(_, let nid, _) = $0 { return nid == doc.id }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.notebook(id: UUID(), notebookID: doc.id, title: doc.title)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func saveNotebook(_ doc: SQLNotebookDocument) async {
        var updated = doc
        updated.updatedAt = Date()
        if let idx = notebooks.firstIndex(where: { $0.id == doc.id }) {
            notebooks[idx] = updated
        } else {
            notebooks.insert(updated, at: 0)
        }
        for i in tabs.indices {
            if case .notebook(let tid, let nid, _) = tabs[i], nid == updated.id {
                tabs[i] = .notebook(id: tid, notebookID: nid, title: updated.title)
            }
        }
        try? await profileStore.saveNotebooks(notebooks)
    }

    func openDashboard(database: String? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        if let existing = tabs.first(where: {
            if case .dashboard(_, let db) = $0 { return db == resolvedDB }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.dashboard(id: UUID(), database: resolvedDB)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func addDashboardTile(title: String, sql: String, database: String?, chartKind: DashboardChartKind = .kpi, alertComparator: DashboardAlertComparator = .none, alertThreshold: Double? = nil) async {
        guard let connID = activeProfile?.id else { return }
        let tile = DashboardTile(
            connectionID: connID,
            database: database ?? activeDatabases.first,
            title: title,
            sql: sql,
            chartKind: chartKind,
            refreshSeconds: 0,
            alertComparator: alertComparator,
            alertThreshold: alertThreshold
        )
        dashboardTiles.append(tile)
        try? await profileStore.saveDashboardTiles(dashboardTiles)
        openDashboard(database: tile.database)
    }

    func saveDashboardTilesList(_ tiles: [DashboardTile]) async {
        dashboardTiles = tiles
        try? await profileStore.saveDashboardTiles(dashboardTiles)
    }

    func openRedisBrowser() {
        if let existing = tabs.first(where: {
            if case .redisBrowser = $0 { return true }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.redisBrowser(id: UUID())
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func saveSemanticGlossary(_ entries: [SemanticGlossaryEntry]) async {
        semanticGlossary = entries
        try? await profileStore.saveSemanticGlossary(entries)
    }

    func semanticContext(for question: String) -> String {
        SemanticRecallEngine.buildSemanticContextBlock(
            question: question,
            glossary: semanticGlossary,
            savedQueries: savedQueries,
            connectionID: activeProfile?.id
        )
    }

    func openTransientConnection(for profile: ConnectionProfile) async throws -> any DatabaseConnection {
        let password = try? secretStore.getSecret(forKey: profile.id.uuidString)
        let sshSecret = savedSSHSecret(for: profile)
        return try await makeDriver(for: profile.kind).connect(profile: profile, password: password, sshSecret: sshSecret)
    }

    /// Executes cross-connection federated SQL referencing `@connection.table` using an ephemeral in-memory SQLite engine.
    func executeFederatedQuery(sql: String) async throws -> QueryResult {
        let rewrite = FederatedQueryParser.rewrite(sql: sql)
        guard rewrite.isFederated else {
            throw DatabaseError.queryFailed("No @connection.table references found in SQL.")
        }

        let stagingConn = try await sqliteDriver.connect(
            profile: ConnectionProfile(name: "FederatedStaging", kind: .sqlite, filePath: ":memory:"),
            password: nil,
            sshSecret: nil
        )
        var transientConnections: [any DatabaseConnection] = [stagingConn]
        defer {
            let toClose = transientConnections
            Task {
                for c in toClose {
                    await c.close()
                }
            }
        }

        for ref in rewrite.references {
            let matchedProfile: ConnectionProfile? = {
                if let active = activeProfile,
                   active.name.caseInsensitiveCompare(ref.connectionName) == .orderedSame {
                    return active
                }
                return profiles.first { $0.name.caseInsensitiveCompare(ref.connectionName) == .orderedSame }
            }()
            guard let targetProfile = matchedProfile else {
                throw DatabaseError.invalidConfiguration(
                    t("未找到名为 '\(ref.connectionName)' 的已保存连接。", "No saved connection named '\(ref.connectionName)'.")
                )
            }

            let sourceConn: any DatabaseConnection
            if let active = activeProfile, active.id == targetProfile.id,
               let activeConn = connection(for: ref.databaseName ?? targetProfile.databaseName) {
                sourceConn = activeConn
            } else {
                let opened = try await openTransientConnection(for: targetProfile)
                transientConnections.append(opened)
                sourceConn = opened
            }

            let targetDB = ref.databaseName ?? targetProfile.effectiveDatabases.first
            let fetched = try await sourceConn.fetchTableData(
                database: targetDB,
                table: ref.tableName,
                page: PageRequest(offset: 0, limit: 5000),
                sort: nil,
                filter: nil
            )

            let colsDef = fetched.columns.enumerated().map { idx, col -> String in
                let colName = col.name.isEmpty ? "col_\(idx)" : col.name
                let upperType = col.declaredType.uppercased()
                let sqliteType: String
                if upperType.contains("INT") {
                    sqliteType = "INTEGER"
                } else if upperType.contains("DOUBLE") || upperType.contains("FLOAT") || upperType.contains("REAL") || upperType.contains("DECIMAL") || upperType.contains("NUMERIC") {
                    sqliteType = "REAL"
                } else {
                    sqliteType = "TEXT"
                }
                return "\(stagingConn.dialect.quoteIdentifier(colName)) \(sqliteType)"
            }.joined(separator: ", ")

            guard !colsDef.isEmpty else {
                throw DatabaseError.queryFailed("Source table '\(ref.rawToken)' has no columns.")
            }

            let quotedLocal = stagingConn.dialect.quoteIdentifier(ref.localAlias)
            _ = try await stagingConn.execute(sql: "CREATE TABLE \(quotedLocal) (\(colsDef));")

            let quotedColList = fetched.columns.enumerated().map { idx, col in
                stagingConn.dialect.quoteIdentifier(col.name.isEmpty ? "col_\(idx)" : col.name)
            }.joined(separator: ", ")

            var inserts: [String] = []
            inserts.reserveCapacity(fetched.rows.count)
            for row in fetched.rows {
                let vals = row.map { stagingConn.dialect.formatLiteral($0) }.joined(separator: ", ")
                inserts.append("INSERT INTO \(quotedLocal) (\(quotedColList)) VALUES (\(vals));")
            }
            if !inserts.isEmpty {
                _ = try await stagingConn.executeBatch(statements: inserts, inTransaction: true)
            }
        }

        return try await stagingConn.execute(sql: rewrite.rewrittenSQL)
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        sqlSessions.removeValue(forKey: id)
        tableDataStates.removeValue(forKey: id)
        pendingChangeCountsByTab.removeValue(forKey: id)
        if selectedTabID == id {
            if tabs.indices.contains(index) {
                selectedTabID = tabs[index].id
            } else {
                selectedTabID = tabs.last?.id
            }
        }
    }

    func closeOtherTabs(keeping id: UUID) {
        let removedIDs = tabs.filter { $0.id != id }.map(\.id)
        for rid in removedIDs {
            sqlSessions.removeValue(forKey: rid)
            tableDataStates.removeValue(forKey: rid)
            pendingChangeCountsByTab.removeValue(forKey: rid)
        }
        tabs.removeAll { $0.id != id }
        selectedTabID = tabs.first?.id
    }

    func closeTabsToRight(of id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removedIDs = tabs.suffix(from: index + 1).map(\.id)
        for rid in removedIDs {
            sqlSessions.removeValue(forKey: rid)
            tableDataStates.removeValue(forKey: rid)
            pendingChangeCountsByTab.removeValue(forKey: rid)
        }
        tabs.removeSubrange((index + 1)...)
        if let selectedTabID, !tabs.contains(where: { $0.id == selectedTabID }) {
            self.selectedTabID = tabs.last?.id
        }
    }

    func closeAllTabs() {
        tabs.removeAll()
        selectedTabID = nil
        sqlSessions.removeAll()
        tableDataStates.removeAll()
        pendingChangeCountsByTab.removeAll()
    }

    func duplicateSQLTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }),
              case .sqlConsole(_, let db, let title) = tab else { return }
        let existingSession = sqlSessions[id]
        openNewSQLConsole(
            database: existingSession?.database ?? db,
            initialTitle: "\(title) Copy",
            initialSQL: existingSession?.sqlText
        )
    }

    func selectTab(at oneBasedIndex: Int) {
        let idx = oneBasedIndex - 1
        guard tabs.indices.contains(idx) else { return }
        selectedTabID = tabs[idx].id
    }

    func selectAdjacentTab(offset: Int) {
        guard !tabs.isEmpty else { return }
        guard let selectedTabID, let idx = tabs.firstIndex(where: { $0.id == selectedTabID }) else {
            self.selectedTabID = tabs.first?.id
            return
        }
        let next = (idx + offset + tabs.count) % tabs.count
        self.selectedTabID = tabs[next].id
    }

    func recordHistory(sql: String, durationMs: Double, succeeded: Bool, errorMessage: String?, rowCount: Int?, database: String? = nil) async {
        guard let connID = activeProfile?.id else { return }
        let item = QueryHistoryItem(
            connectionID: connID,
            sql: sql,
            durationMs: durationMs,
            succeeded: succeeded,
            errorMessage: errorMessage,
            rowCount: rowCount
        )
        history.insert(item, at: 0)
        if history.count > 1000 {
            history = Array(history.prefix(1000))
        }
        try? await profileStore.appendHistory(item)
        if SQLSafetyAnalyzer.analyze(sql).isMutating {
            await recordWriteAudit(
                database: database ?? activeDatabases.first,
                sql: sql,
                affectedRows: rowCount,
                succeeded: succeeded,
                errorMessage: errorMessage
            )
        }
    }

    // MARK: - AI Agent Actions

    func toggleAgentPinnedTable(_ tableName: String) {
        if let idx = agentPinnedTables.firstIndex(of: tableName) {
            agentPinnedTables.remove(at: idx)
        } else {
            agentPinnedTables.append(tableName)
        }
    }

    func sendAgentMessage(_ text: String, includeTabContext: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAgentRunning, activeConnection != nil else { return }

        let userMsg = AgentChatMessage(role: .user, content: trimmed)
        let priorHistory: [AgentConversationTurn] = agentMessages.compactMap { msg in
            switch msg.role {
            case .user: return AgentConversationTurn(role: .user, content: msg.content)
            case .assistant: return AgentConversationTurn(role: .assistant, content: msg.content)
            case .error: return nil
            }
        }
        agentMessages.append(userMsg)
        isAgentRunning = true
        agentLiveSteps = []
        agentStreamingText = ""
        agentCurrentStepText = "Thinking..."

        // Parse `@table_name` tokens from prompt and combine with UI-pinned tables.
        var mentionedTables = agentPinnedTables
        let knownNames = Set(objects.filter { $0.kind == .table || $0.kind == .view }.map(\.name))
        let atRegex = try? NSRegularExpression(pattern: "@([A-Za-z0-9_\\.]+)")
        if let atRegex {
            let matches = atRegex.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
            for m in matches {
                if let r = Range(m.range(at: 1), in: trimmed) {
                    let cand = String(trimmed[r])
                    if knownNames.contains(cand), !mentionedTables.contains(cand) {
                        mentionedTables.append(cand)
                    }
                }
            }
        }
        let pinnedSchemaText: String? = {
            guard !mentionedTables.isEmpty else { return nil }
            let blocks = mentionedTables.compactMap { tbl -> String? in
                guard let cols = cachedColumns(database: activeDatabases.first, table: tbl), !cols.isEmpty else { return nil }
                let colLines = cols.map { "  - \($0.name): \($0.declaredType)\($0.isPrimaryKey ? " PK" : "")\($0.isNullable ? "" : " NOT NULL")" }
                return "\(tbl):\n" + colLines.joined(separator: "\n")
            }
            return blocks.isEmpty ? nil : blocks.joined(separator: "\n")
        }()

        let ctx = AgentRuntimeContext(
            dialectKind: activeProfile?.kind ?? .sqlite,
            databaseName: activeDatabases.first ?? activeProfile?.databaseName,
            activeDatabases: activeDatabases,
            mode: agentMode,
            isConnectionReadOnly: isReadOnlyEffective,
            isProduction: activeProfile?.environment == .production,
            activeTabSummary: includeTabContext ? activeTabContextSummary() : nil,
            pinnedTables: mentionedTables,
            pinnedSchemaText: pinnedSchemaText,
            maskQueryResultsForLLM: maskQueryResultsForLLM,
            maskingRules: maskingRules,
            semanticContextBlock: semanticContext(for: trimmed)
        )
        let toolbox = DatabaseAgentToolbox(context: ctx) { [weak self] db in
            await MainActor.run {
                self?.connection(for: db)
            }
        }
        let modelProfile = aiConfig.activeProfile
        let apiKey = loadAIApiKey(for: modelProfile.id)
        let selectedAgentEngine = agentEngine
        let targetConnectionProfile = activeProfile

        agentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let progress: @Sendable (AgentRunProgress) async -> Void = { [weak self] event in
                    await MainActor.run {
                        guard let self else { return }
                        switch event {
                        case .stepStarted(let toolName, let summary):
                            self.agentCurrentStepText = "\(toolName): \(summary)"
                        case .stepCompleted(let step):
                            self.agentLiveSteps.append(step)
                            self.agentStreamingText = ""
                        case .tokenDelta(let delta):
                            self.agentStreamingText += delta
                        }
                    }
                }

                let result: AgentRunResult
                switch selectedAgentEngine {
                case .codexCLI:
                    guard let targetConnectionProfile else {
                        throw CodexAgentError.appExecutableUnavailable
                    }
                    result = try await codexAgentRunner.run(
                        prompt: trimmed,
                        history: priorHistory,
                        context: ctx,
                        connectionProfile: targetConnectionProfile,
                        onProgress: progress
                    )
                case .configuredModel:
                    result = try await agentRunner.run(
                        prompt: trimmed,
                        history: priorHistory,
                        context: ctx,
                        toolbox: toolbox,
                        profile: modelProfile,
                        apiKey: apiKey,
                        onProgress: progress
                    )
                }
                guard !Task.isCancelled else { return }
                let assistantMsg = AgentChatMessage(
                    role: .assistant,
                    content: result.answer,
                    toolSteps: result.toolSteps,
                    extractedSQL: result.extractedSQL,
                    queryPreviews: result.queryPreviews,
                    proposals: result.proposals
                )
                self.agentMessages.append(assistantMsg)
            } catch is CancellationError {
                self.agentMessages.append(
                    AgentChatMessage(role: .error, content: "Stopped by user.", toolSteps: self.agentLiveSteps)
                )
            } catch {
                AppLogger.shared.error("AIAgent", "Agent run failed: \(error.localizedDescription)")
                self.agentMessages.append(
                    AgentChatMessage(role: .error, content: error.localizedDescription, toolSteps: self.agentLiveSteps)
                )
            }
            self.isAgentRunning = false
            self.agentCurrentStepText = nil
            self.agentLiveSteps = []
            self.agentStreamingText = ""
            self.agentTask = nil
            await self.persistActiveAgentChat()
        }
    }

    func selectAgentEngine(_ engine: AgentEngine) {
        agentEngine = engine
        UserDefaults.standard.set(engine.rawValue, forKey: "querix.ai_agent_engine")
    }

    func stopAgentRun() {
        agentTask?.cancel()
        Task { await codexAgentRunner.cancelCurrentRun() }
        agentTask = nil
        if isAgentRunning {
            isAgentRunning = false
            agentCurrentStepText = nil
        }
    }

    func clearAgentChat() {
        stopAgentRun()
        agentMessages.removeAll()
        agentLiveSteps.removeAll()
        Task { await persistActiveAgentChat() }
    }

    private func persistActiveAgentChat() async {
        guard let profileID = activeProfile?.id else { return }
        try? await aiConfigStore.saveAgentMessages(agentMessages, connectionID: profileID)
    }

    // MARK: - Saved Queries

    func saveQuery(name: String, sql: String, database: String?, folder: String? = nil) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let now = Date()
        let item = SavedQuery(
            name: trimmedName,
            sql: sql,
            folder: folder?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : folder,
            database: database,
            connectionID: activeProfile?.id,
            createdAt: now,
            updatedAt: now
        )
        savedQueries.insert(item, at: 0)
        try? await profileStore.saveSavedQueries(savedQueries)
        statusMessage = t("已收藏 SQL '\(trimmedName)'", "Saved query '\(trimmedName)'")
    }

    func deleteSavedQuery(_ id: UUID) async {
        savedQueries.removeAll { $0.id == id }
        try? await profileStore.saveSavedQueries(savedQueries)
    }

    // MARK: - Workspace Session Save / Restore

    func saveCurrentWorkspaceSession() async {
        guard let profileID = activeProfile?.id else { return }
        guard !tabs.isEmpty else {
            workspaceSessions.removeAll { $0.connectionID == profileID }
            try? await profileStore.saveWorkspaceSessions(workspaceSessions)
            return
        }
        let snapshots: [WorkspaceTabSnapshot] = tabs.map { tab in
            switch tab {
            case .tableMetadata(_, let db):
                return WorkspaceTabSnapshot(kind: .tableMetadataList, database: db)
            case .tableData(_, let db, let table):
                return WorkspaceTabSnapshot(kind: .tableData, database: db, tableName: table)
            case .tableStructure(_, let db, let table):
                return WorkspaceTabSnapshot(kind: .tableStructure, database: db, tableName: table)
            case .erDiagram(_, let db):
                return WorkspaceTabSnapshot(kind: .erDiagram, database: db)
            case .notebook(_, let notebookID, let title):
                return WorkspaceTabSnapshot(kind: .notebook, tableName: notebookID.uuidString, title: title)
            case .dashboard(_, let db):
                return WorkspaceTabSnapshot(kind: .dashboard, database: db)
            case .redisBrowser:
                return WorkspaceTabSnapshot(kind: .redisBrowser)
            case .sqlConsole(let id, let db, let title):
                return WorkspaceTabSnapshot(
                    kind: .sqlConsole,
                    database: sqlSessions[id]?.database ?? db,
                    title: title,
                    sqlText: sqlSessions[id]?.sqlText
                )
            }
        }
        let selectedIndex = selectedTabID.flatMap { sid in tabs.firstIndex(where: { $0.id == sid }) } ?? 0
        let snap = WorkspaceSessionSnapshot(connectionID: profileID, tabs: snapshots, selectedTabIndex: selectedIndex)
        if let idx = workspaceSessions.firstIndex(where: { $0.connectionID == profileID }) {
            workspaceSessions[idx] = snap
        } else {
            workspaceSessions.append(snap)
        }
        try? await profileStore.saveWorkspaceSessions(workspaceSessions)
    }

    private func restoreWorkspaceSession(for profileID: UUID) -> Bool {
        guard let snap = workspaceSessions.first(where: { $0.connectionID == profileID }),
              !snap.tabs.isEmpty else {
            return false
        }
        var restored: [WorkspaceTabKind] = []
        for item in snap.tabs {
            let tabID = UUID()
            switch item.kind {
            case .tableMetadataList:
                if let db = item.database, activeDatabases.contains(db) {
                    selectedSidebarDatabase = db
                }
                restored.append(.tableMetadata(id: tabID, database: nil))
            case .tableData:
                if let t = item.tableName {
                    restored.append(.tableData(id: tabID, database: item.database, tableName: t))
                }
            case .tableStructure:
                if let t = item.tableName {
                    restored.append(.tableStructure(id: tabID, database: item.database, tableName: t))
                }
            case .erDiagram:
                restored.append(.erDiagram(id: tabID, database: item.database))
            case .notebook:
                if let rawID = item.tableName, let nid = UUID(uuidString: rawID),
                   let doc = notebooks.first(where: { $0.id == nid }) {
                    restored.append(.notebook(id: tabID, notebookID: doc.id, title: doc.title))
                }
            case .dashboard:
                restored.append(.dashboard(id: tabID, database: item.database))
            case .redisBrowser:
                restored.append(.redisBrowser(id: tabID))
            case .sqlConsole:
                let title = item.title ?? "Query \(consoleCounter)"
                consoleCounter += 1
                if let sql = item.sqlText {
                    initialSQLByConsoleID[tabID] = sql
                }
                restored.append(.sqlConsole(id: tabID, database: item.database, title: title))
            }
        }
        guard !restored.isEmpty else { return false }
        tabs = restored
        let safeIdx = restored.indices.contains(snap.selectedTabIndex) ? snap.selectedTabIndex : 0
        selectedTabID = restored[safeIdx].id
        return true
    }

    // MARK: - Server Activity & SQLite Maintenance

    func fetchServerActivity() async throws -> [ServerActivityItem] {
        guard let profile = activeProfile, let conn = activeConnection else { return [] }
        switch profile.kind {
        case .mysql:
            let res = try await conn.execute(sql: "SHOW FULL PROCESSLIST;")
            return res.rows.compactMap { row in
                guard row.count >= 8 else { return nil }
                let cmd = row[4].displayText
                let state = row[6].displayText
                return ServerActivityItem(
                    pid: row[0].displayText,
                    user: "\(row[1].displayText)@\(row[2].displayText)",
                    database: row[3].isNull ? "—" : row[3].displayText,
                    state: state.isEmpty || row[6].isNull ? cmd : state,
                    durationText: "\(row[5].displayText)s",
                    query: row[7].isNull ? "" : row[7].displayText,
                    isWaiting: state.lowercased().contains("lock") || state.lowercased().contains("wait")
                )
            }
        case .postgresql:
            let sql = """
            SELECT
                pid::text,
                COALESCE(usename, ''),
                COALESCE(datname, ''),
                COALESCE(state, ''),
                COALESCE(ROUND(EXTRACT(EPOCH FROM (now() - query_start))::numeric, 2)::text || 's', '—'),
                COALESCE(query, ''),
                wait_event IS NOT NULL
            FROM pg_stat_activity
            ORDER BY (state = 'active') DESC, query_start DESC NULLS LAST
            LIMIT 100;
            """
            let res = try await conn.execute(sql: sql)
            return res.rows.compactMap { row in
                guard row.count >= 7 else { return nil }
                let waiting: Bool = {
                    if case .boolean(let b) = row[6] { return b }
                    return false
                }()
                return ServerActivityItem(
                    pid: row[0].displayText,
                    user: row[1].displayText,
                    database: row[2].displayText,
                    state: row[3].displayText,
                    durationText: row[4].displayText,
                    query: row[5].displayText,
                    isWaiting: waiting
                )
            }
        case .sqlite, .duckdb, .mongodb:
            return []
        case .clickhouse:
            let sql = "SELECT query_id, user, current_database, toString(round(elapsed, 2)) || 's', left(query, 180) FROM system.processes LIMIT 100;"
            let res = try await conn.execute(sql: sql)
            return res.rows.compactMap { row in
                guard row.count >= 5 else { return nil }
                return ServerActivityItem(
                    pid: row[0].displayText,
                    user: row[1].displayText,
                    database: row[2].displayText,
                    state: "running",
                    durationText: row[3].displayText,
                    query: row[4].displayText
                )
            }
        case .redis:
            let res = try await conn.execute(sql: "CLIENT LIST")
            let rawText = res.rows.first?.first?.displayText ?? ""
            return rawText.split(separator: "\n").compactMap { line -> ServerActivityItem? in
                let fields = line.split(separator: " ").reduce(into: [String: String]()) { acc, pair in
                    let kv = pair.split(separator: "=", maxSplits: 1)
                    if kv.count == 2 { acc[String(kv[0])] = String(kv[1]) }
                }
                guard let id = fields["id"] else { return nil }
                return ServerActivityItem(
                    pid: id,
                    user: fields["user"] ?? "default",
                    database: "db\(fields["db"] ?? "0")",
                    state: fields["cmd"] ?? "idle",
                    durationText: "\(fields["idle"] ?? "0")s",
                    query: fields["addr"] ?? ""
                )
            }
        }
    }

    func killServerSession(pid: String) async throws {
        guard let profile = activeProfile, let conn = activeConnection else { return }
        switch profile.kind {
        case .mysql:
            if let pidInt = Int64(pid) { _ = try await conn.execute(sql: "KILL \(pidInt);") }
        case .postgresql:
            if let pidInt = Int64(pid) { _ = try await conn.execute(sql: "SELECT pg_terminate_backend(\(pidInt));") }
        case .redis:
            if let pidInt = Int64(pid) { _ = try await conn.execute(sql: "CLIENT KILL ID \(pidInt)") }
        case .clickhouse:
            _ = try await conn.execute(sql: "KILL QUERY WHERE query_id = \(conn.dialect.formatLiteral(.text(pid))) SYNC")
        case .sqlite, .duckdb, .mongodb:
            break
        }
    }

    func streamExportTableToURL(database: String?, tableName: String, format: ExportFormat, destinationURL: URL) async throws -> Int {
        guard let conn = connection(for: database) else {
            throw DatabaseError.closed
        }
        return try await StreamingExporter.streamExportTable(
            connection: conn,
            database: database,
            tableName: tableName,
            format: format,
            destinationURL: destinationURL
        )
    }

    func fetchSQLiteMaintenanceInfo() async throws -> SQLiteMaintenanceInfo {
        guard let conn = activeConnection, activeProfile?.kind == .sqlite else {
            return SQLiteMaintenanceInfo()
        }
        let pageSize = (try? await conn.execute(sql: "PRAGMA page_size;").rows.first?.first?.int64Value) ?? 0
        let pageCount = (try? await conn.execute(sql: "PRAGMA page_count;").rows.first?.first?.int64Value) ?? 0
        let freelist = (try? await conn.execute(sql: "PRAGMA freelist_count;").rows.first?.first?.int64Value) ?? 0
        let journal = (try? await conn.execute(sql: "PRAGMA journal_mode;").rows.first?.first?.nonEmptyString) ?? "delete"
        return SQLiteMaintenanceInfo(
            pageSize: pageSize,
            pageCount: pageCount,
            freelistCount: freelist,
            journalMode: journal,
            integrityCheck: nil
        )
    }

    func exportFullTableDataBytes(database: String?, tableName: String, format: ExportFormat) async throws -> Data {
        guard let conn = connection(for: database) else {
            throw DatabaseError.closed
        }
        var allRows: [[CellValue]] = []
        var cols: [ColumnMetadata] = []
        var pkCols: [String] = []
        let chunk = 1000
        var offset = 0

        while true {
            let page = try await conn.fetchTableData(
                database: database,
                table: tableName,
                page: PageRequest(offset: offset, limit: chunk),
                sort: nil,
                filter: nil
            )
            if cols.isEmpty {
                cols = page.columns
                pkCols = page.primaryKeyColumns
            }
            allRows.append(contentsOf: page.rows)
            if page.rows.count < chunk || allRows.count >= 50_000 { break }
            offset += chunk
        }

        let merged = QueryResult(
            columns: cols,
            rows: allRows,
            totalRowCount: Int64(allRows.count),
            sourceTable: tableName,
            primaryKeyColumns: pkCols
        )
        return ResultExporter.exportData(
            result: merged,
            format: format,
            tableName: tableName,
            primaryKeys: pkCols,
            dialect: conn.dialect,
            kind: conn.profile.kind
        )
    }

    func exportFullTableData(database: String?, tableName: String, format: ExportFormat) async throws -> String {
        let data = try await exportFullTableDataBytes(database: database, tableName: tableName, format: format)
        return String(data: data, encoding: .utf8) ?? ""
    }

    func requestDangerConfirmationIfNeeded(
        for statements: [String],
        onConfirm: @escaping @MainActor () -> Void
    ) {
        let risk = SQLSafetyAnalyzer.highestRisk(in: statements)
        if risk.requiresConfirmation, let warning = risk.warningMessage {
            let expectedName: String? = (activeProfile?.environment == .production) ? activeProfile?.name : nil
            dangerPrompt = PendingDangerPrompt(
                statements: statements,
                warning: warning,
                expectedConfirmName: expectedName,
                onConfirm: onConfirm
            )
        } else {
            onConfirm()
        }
    }

    func approveMutationProposal(messageID: UUID, proposalID: UUID, editedSQL: String? = nil) async {
        guard let msgIdx = agentMessages.firstIndex(where: { $0.id == messageID }),
              let propIdx = agentMessages[msgIdx].proposals.firstIndex(where: { $0.id == proposalID }) else {
            return
        }
        let proposal = agentMessages[msgIdx].proposals[propIdx]
        let finalSQL = (editedSQL ?? proposal.sql).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalSQL.isEmpty else { return }

        guard !isReadOnlyEffective else {
            agentMessages[msgIdx].proposals[propIdx].status = .failed("Connection is Read-Only locked.")
            return
        }
        guard let conn = connection(for: proposal.database) else {
            agentMessages[msgIdx].proposals[propIdx].status = .failed("No active connection.")
            return
        }

        do {
            if activeProfile?.kind == .mysql, let db = proposal.database, !db.isEmpty {
                _ = try? await conn.execute(sql: "USE \(conn.dialect.quoteIdentifier(db));")
            }
            let stmts = SQLStatementSplitter.split(finalSQL)
            let effectiveStmts = stmts.isEmpty ? [finalSQL] : stmts
            for s in effectiveStmts {
                await captureUndoBackupIfNeeded(database: proposal.database, sql: s)
            }
            let affected = try await conn.executeBatch(statements: effectiveStmts, inTransaction: true)
            agentMessages[msgIdx].proposals[propIdx].sql = finalSQL
            agentMessages[msgIdx].proposals[propIdx].status = .executed(affectedRows: affected)
            statusMessage = "Agent mutation applied (\(affected) affected rows)"
            await recordHistory(sql: finalSQL, durationMs: 0, succeeded: true, errorMessage: nil, rowCount: affected)
            await refreshSchema()
        } catch {
            agentMessages[msgIdx].proposals[propIdx].status = .failed(error.localizedDescription)
        }
    }

    func rejectMutationProposal(messageID: UUID, proposalID: UUID) {
        guard let msgIdx = agentMessages.firstIndex(where: { $0.id == messageID }),
              let propIdx = agentMessages[msgIdx].proposals.firstIndex(where: { $0.id == proposalID }) else {
            return
        }
        agentMessages[msgIdx].proposals[propIdx].status = .rejected
    }

    func activeTabContextSummary() -> String? {
        guard let selectedTabID, let tab = tabs.first(where: { $0.id == selectedTabID }) else {
            return nil
        }
        switch tab {
        case .tableData(_, let db, let tableName):
            return "Active Tab: Table Data '\(db.map { "\($0)." } ?? "")\(tableName)'"
        case .tableStructure(_, let db, let tableName):
            return "Active Tab: Table Structure '\(db.map { "\($0)." } ?? "")\(tableName)'"
        case .tableMetadata(_, let db):
            return "Active Tab: Table Metadata Overview (\(db ?? "All Mounted DBs"))"
        case .erDiagram(_, let db):
            return "Active Tab: ER Diagram (\(db ?? "default"))"
        case .notebook(_, _, let title):
            return "Active Tab: SQL Notebook Runbook '\(title)'"
        case .dashboard(_, let db):
            return "Active Tab: Monitoring Dashboard (\(db ?? "default"))"
        case .redisBrowser:
            return "Active Tab: Redis Key Browser"
        case .sqlConsole(let id, let db, _):
            let session = sqlSessions[id]
            let targetDB = session?.database ?? db ?? "default"
            var parts = ["Active Tab: SQL Console (DB: \(targetDB))"]
            if let sql = session?.sqlText.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty {
                parts.append("Editor SQL:\n```sql\n\(String(sql.prefix(1500)))\n```")
            }
            if let err = session?.errorMessage, !err.isEmpty {
                parts.append("Latest SQL Error: \(err)")
            }
            return parts.joined(separator: "\n")
        }
    }

    func createAndConnectSampleDatabase() async {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("Querix/Samples", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("sample_company.sqlite")

        let profile = ConnectionProfile(
            name: "Sample Company DB",
            kind: .sqlite,
            environment: .development,
            isReadOnly: false,
            filePath: dbURL.path,
            groupName: "Samples"
        )

        do {
            let needsSeed = !FileManager.default.fileExists(atPath: dbURL.path)
            let conn = try await sqliteDriver.connect(profile: profile, password: nil)
            if needsSeed {
                let seedStatements = [
                    """
                    CREATE TABLE departments (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        name TEXT NOT NULL UNIQUE,
                        budget REAL NOT NULL DEFAULT 0,
                        location TEXT
                    );
                    """,
                    """
                    CREATE TABLE employees (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        full_name TEXT NOT NULL,
                        email TEXT UNIQUE,
                        role TEXT NOT NULL,
                        salary REAL NOT NULL,
                        is_active INTEGER NOT NULL DEFAULT 1,
                        department_id INTEGER REFERENCES departments(id) ON DELETE SET NULL,
                        hired_at TEXT NOT NULL
                    );
                    """,
                    """
                    CREATE TABLE projects (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        code TEXT NOT NULL UNIQUE,
                        title TEXT NOT NULL,
                        lead_id INTEGER REFERENCES employees(id) ON DELETE SET NULL,
                        status TEXT NOT NULL DEFAULT 'active'
                    );
                    """,
                    "CREATE INDEX idx_employees_department ON employees(department_id);",
                    "CREATE INDEX idx_employees_role ON employees(role);",
                    "CREATE VIEW v_employee_directory AS SELECT e.id, e.full_name, e.role, d.name AS department, e.salary FROM employees e LEFT JOIN departments d ON d.id = e.department_id;",
                    "INSERT INTO departments (name, budget, location) VALUES ('Engineering', 1200000, 'San Francisco'), ('Design', 450000, 'New York'), ('Data Platform', 780000, 'Seattle');",
                    """
                    INSERT INTO employees (full_name, email, role, salary, is_active, department_id, hired_at) VALUES
                    ('Alice Chen', 'alice@company.dev', 'Staff Engineer', 185000, 1, 1, '2022-03-14'),
                    ('Bob Martinez', 'bob@company.dev', 'Product Designer', 148000, 1, 2, '2023-07-01'),
                    ('Clara Kim', 'clara@company.dev', 'Data Architect', 176000, 1, 3, '2021-11-08'),
                    ('David Patel', 'david@company.dev', 'Systems Engineer', 162000, 1, 1, '2024-01-19'),
                    ('Elena Rossi', 'elena@company.dev', 'Design Lead', 169000, 0, 2, '2020-05-22');
                    """,
                    """
                    INSERT INTO projects (code, title, lead_id, status) VALUES
                    ('PRJ-101', 'Query Engine v2', 1, 'active'),
                    ('PRJ-102', 'macOS Design System', 2, 'active'),
                    ('PRJ-103', 'Warehouse Pipeline', 3, 'planning');
                    """
                ]
                _ = try await conn.executeBatch(statements: seedStatements, inTransaction: true)
            }
            await conn.close()

            if !profiles.contains(where: { $0.filePath == dbURL.path }) {
                await saveProfile(profile, password: nil)
                await connect(to: profile)
            } else if let existing = profiles.first(where: { $0.filePath == dbURL.path }) {
                await connect(to: existing)
            }
        } catch {
            AppLogger.shared.error("AppState", "createAndConnectSampleDatabase failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    private func makeDriver(for kind: DatabaseKind) throws -> any DatabaseDriver {
        switch kind {
        case .sqlite:
            return sqliteDriver
        case .postgresql:
            return postgresDriver
        case .mysql:
            return mysqlDriver
        case .redis:
            return redisDriver
        case .duckdb:
            return duckdbDriver
        case .clickhouse:
            return clickhouseDriver
        case .mongodb:
            return mongoDriver
        }
    }
}
