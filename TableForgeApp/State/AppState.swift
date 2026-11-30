import Foundation
import Observation
import AppKit
import TableForgeCore
import DriverSQLite
import DriverPostgres
import DriverMySQL
import SecurityStore
import AIAssistant

enum WorkspaceTabKind: Hashable, Identifiable {
    case tableMetadata(id: UUID, database: String?)
    case tableData(id: UUID, database: String?, tableName: String)
    case tableStructure(id: UUID, database: String?, tableName: String)
    case sqlConsole(id: UUID, database: String?, title: String)
    case erDiagram(id: UUID, database: String?)

    var id: UUID {
        switch self {
        case .tableMetadata(let id, _),
             .tableData(let id, _, _),
             .tableStructure(let id, _, _),
             .sqlConsole(let id, _, _),
             .erDiagram(let id, _):
            return id
        }
    }

    var database: String? {
        switch self {
        case .tableMetadata(_, let db),
             .tableData(_, let db, _),
             .tableStructure(_, let db, _),
             .sqlConsole(_, let db, _),
             .erDiagram(_, let db):
            return db
        }
    }

    func displayTitle(showDatabasePrefix: Bool) -> String {
        switch self {
        case .tableMetadata(_, let db):
            if let db {
                return showDatabasePrefix ? "Tables: \(db)" : "Tables (\(db))"
            }
            return "All Tables"
        case .tableData(_, let db, let tableName):
            return (showDatabasePrefix && db != nil) ? "\(db!).\(tableName)" : tableName
        case .tableStructure(_, let db, let tableName):
            let prefix = (showDatabasePrefix && db != nil) ? "\(db!)." : ""
            return "\(prefix)\(tableName) (Schema)"
        case .sqlConsole(_, let db, let title):
            return (showDatabasePrefix && db != nil) ? "\(title) [\(db!)]" : title
        case .erDiagram(_, let db):
            return (showDatabasePrefix && db != nil) ? "ER: \(db!)" : "ER Diagram"
        }
    }

    var iconName: String {
        switch self {
        case .tableMetadata: return "list.bullet.below.rectangle"
        case .tableData: return "tablecells"
        case .tableStructure: return "list.bullet.rectangle"
        case .sqlConsole: return "terminal"
        case .erDiagram: return "point.3.connected.trianglepath.dotted"
        }
    }
}

struct PendingDangerPrompt: Identifiable {
    let id = UUID()
    let statements: [String]
    let warning: String
    let onConfirm: @MainActor () -> Void
}

struct SQLConsoleSession {
    var sqlText: String
    var database: String?
    var results: [QueryResult] = []
    var selectedResultIndex: Int = 0
    var errorMessage: String?
    var statusBanner: String?
}

struct TableDataViewState {
    var pageIndex: Int = 0
    var pageSize: Int = 200
    var sortOrder: TableSortOrder?
    var filterColumn: String = ""
    var filterOperator: FilterOperator = .contains
    var filterValue: String = ""
    var activeFilter: TableFilter?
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
    var objectsByDatabase: [String: [DatabaseObjectSummary]] = [:]
    var tableMetadataByDatabase: [String: [TableMetadataSummary]] = [:]
    var objects: [DatabaseObjectSummary] = []
    var cachedColumnsByTable: [String: [ColumnMetadata]] = [:]
    var history: [QueryHistoryItem] = []

    var tabs: [WorkspaceTabKind] = []
    var selectedTabID: UUID?
    var sqlSessions: [UUID: SQLConsoleSession] = [:]
    var tableDataStates: [UUID: TableDataViewState] = [:]
    var pendingChangeCountsByTab: [UUID: Int] = [:]

    var sidebarSearchText: String = ""
    var isConnecting: Bool = false
    var isLoadingSchema: Bool = false
    var statusMessage: String?
    var errorMessage: String?

    var showConnectionSheet: Bool = false
    var showLogViewerSheet: Bool = false
    var showQuickOpenPalette: Bool = false
    var editingProfile: ConnectionProfile?
    var dangerPrompt: PendingDangerPrompt?
    var initialSQLByConsoleID: [UUID: String] = [:]

    private let profileStore = ProfileStore()
    private let secretStore: any SecretStore = VaultSecretStore()
    private let aiConfigStore = AIConfigStore()
    let aiService = AIService()
    var aiConfig = AIConfiguration()
    private let sqliteDriver = SQLiteDriver()
    private let postgresDriver = PostgresDriver()
    private let mysqlDriver = MySQLDriver()
    private var consoleCounter = 1

    init() {
        Task {
            await loadInitialData()
        }
    }

    var isReadOnlyEffective: Bool {
        activeProfile?.isReadOnly ?? false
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
        AppLogger.shared.info("AppState", "Launching TableForge; loading saved profiles and AI config")
        aiConfig = await aiConfigStore.load()
        do {
            profiles = try await profileStore.loadProfiles()
            history = try await profileStore.loadHistory()
        } catch {
            AppLogger.shared.error("AppState", "Failed to load initial data: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func loadAIApiKey() -> String? {
        try? secretStore.getSecret(forKey: "ai.api_key")
    }

    func savedPassword(for profile: ConnectionProfile) -> String? {
        try? secretStore.getSecret(forKey: profile.id.uuidString)
    }

    func saveAIConfiguration(_ config: AIConfiguration, apiKey: String) async {
        aiConfig = config
        do {
            try await aiConfigStore.save(config)
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedKey.isEmpty {
                try? secretStore.deleteSecret(forKey: "ai.api_key")
            } else {
                try? secretStore.setSecret(trimmedKey, forKey: "ai.api_key")
            }
        } catch {
            AppLogger.shared.error("AppState", "saveAIConfiguration failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func saveProfile(_ profile: ConnectionProfile, password: String?) async {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }

        if let password, !password.isEmpty {
            try? secretStore.setSecret(password, forKey: profile.id.uuidString)
        }

        do {
            try await profileStore.saveProfiles(profiles)
        } catch {
            AppLogger.shared.error("AppState", "saveProfile failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func deleteProfile(_ profile: ConnectionProfile) async {
        if activeProfile?.id == profile.id {
            await disconnect()
        }
        profiles.removeAll { $0.id == profile.id }
        try? secretStore.deleteSecret(forKey: profile.id.uuidString)
        do {
            try await profileStore.saveProfiles(profiles)
        } catch {
            AppLogger.shared.error("AppState", "deleteProfile failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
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
            createdAt: now,
            updatedAt: now
        )
        let password = savedPassword(for: profile)
        await saveProfile(copy, password: password)
        statusMessage = "Duplicated connection '\(profile.name)'"
    }

    func testConnection(profile: ConnectionProfile, password: String?) async -> Result<Void, Error> {
        do {
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password)
            try await conn.testConnection()
            await conn.close()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func fetchDatabases(profile: ConnectionProfile, password: String?) async -> Result<[String], Error> {
        do {
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password)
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
            let conn = try await makeDriver(for: profile.kind).connect(profile: profile, password: password)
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

            statusMessage = "Connected to \(profile.name)"
            AppLogger.shared.info("AppState", "Connected to '\(profile.name)' with active DBs: \(activeDatabases)")
            await refreshSchema()

            if tabs.isEmpty {
                openNewSQLConsole(database: activeDatabases.first)
                openTableMetadataList(database: activeDatabases.count > 1 ? nil : activeDatabases.first)
            }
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
        objectsByDatabase = [:]
        tableMetadataByDatabase = [:]
        objects = []
        cachedColumnsByTable = [:]
        tabs = []
        selectedTabID = nil
        sqlSessions = [:]
        tableDataStates = [:]
        pendingChangeCountsByTab = [:]
    }

    func toggleMountedDatabase(_ databaseName: String) async {
        guard var profile = activeProfile else { return }
        if let idx = activeDatabases.firstIndex(of: databaseName) {
            activeDatabases.remove(at: idx)
            objectsByDatabase.removeValue(forKey: databaseName)
            tableMetadataByDatabase.removeValue(forKey: databaseName)
            if profile.kind == .postgresql, let conn = connectionsByDatabase.removeValue(forKey: databaseName) {
                if let active = activeConnection, ObjectIdentifier(active as AnyObject) != ObjectIdentifier(conn as AnyObject) {
                    await conn.close()
                }
            }
        } else {
            activeDatabases.append(databaseName)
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
        isLoadingSchema = true
        defer { isLoadingSchema = false }

        do {
            if profile.kind.isFileBased {
                let fetched = try await primaryConn.listObjects(database: nil)
                objectsByDatabase = ["main": fetched]
                objects = fetched
                let meta = (try? await primaryConn.listTableMetadata(database: "main")) ?? []
                tableMetadataByDatabase = ["main": meta]
                cachedColumnsByTable = (try? await primaryConn.listAllColumns(database: nil)) ?? [:]
                return
            }

            let targetDBs = activeDatabases.isEmpty ? (profile.effectiveDatabases.isEmpty ? [] : profile.effectiveDatabases) : activeDatabases
            var mergedObjects: [DatabaseObjectSummary] = []
            var newByDB: [String: [DatabaseObjectSummary]] = [:]
            var newMetadataByDB: [String: [TableMetadataSummary]] = [:]
            var newColumnCache: [String: [ColumnMetadata]] = [:]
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
                    of: (String, [DatabaseObjectSummary], [TableMetadataSummary], [String: [ColumnMetadata]]).self
                ) { group in
                    for (db, dbConn) in perDBConnections {
                        group.addTask {
                            async let objsTask = dbConn.listObjects(database: db)
                            async let metaTask = try? dbConn.listTableMetadata(database: db)
                            async let colsTask = try? dbConn.listAllColumns(database: db)
                            let objs = try await objsTask
                            let meta = await metaTask ?? []
                            let cols = await colsTask ?? [:]
                            return (db, objs, meta, cols)
                        }
                    }
                    var collected: [(String, [DatabaseObjectSummary], [TableMetadataSummary], [String: [ColumnMetadata]])] = []
                    for try await entry in group {
                        collected.append(entry)
                    }
                    return collected
                }
                for (db, dbObjects, meta, colsMap) in results {
                    newByDB[db] = dbObjects
                    mergedObjects.append(contentsOf: dbObjects)
                    newMetadataByDB[db] = meta
                    for (tbl, cols) in colsMap {
                        newColumnCache[tbl] = cols
                        newColumnCache["\(db).\(tbl)"] = cols
                    }
                }
            } else {
                for (db, dbConn) in perDBConnections {
                    let dbObjects = try await dbConn.listObjects(database: db)
                    newByDB[db] = dbObjects
                    mergedObjects.append(contentsOf: dbObjects)
                    if let meta = try? await dbConn.listTableMetadata(database: db) {
                        newMetadataByDB[db] = meta
                    }
                    if let colsMap = try? await dbConn.listAllColumns(database: db) {
                        for (tbl, cols) in colsMap {
                            newColumnCache[tbl] = cols
                            if targetDBs.count > 1 {
                                newColumnCache["\(db).\(tbl)"] = cols
                            }
                        }
                    }
                }
            }

            objectsByDatabase = newByDB
            tableMetadataByDatabase = newMetadataByDB
            objects = mergedObjects
            cachedColumnsByTable = newColumnCache
        } catch {
            AppLogger.shared.error("AppState", "refreshSchema failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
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

    func loadColumnsIfNeeded(database: String?, table: String) async -> [ColumnMetadata] {
        if let existing = cachedColumns(database: database, table: table) {
            return existing
        }
        guard let conn = connection(for: database) else { return [] }
        if let desc = try? await conn.describeTable(database: database, table: table) {
            if let database {
                cachedColumnsByTable["\(database).\(table)"] = desc.columns
            }
            cachedColumnsByTable[table] = desc.columns
            return desc.columns
        }
        return []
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
        let resolvedDB: String? = {
            if let database { return database }
            return activeDatabases.count == 1 ? activeDatabases.first : nil
        }()
        if let existing = tabs.first(where: {
            if case .tableMetadata(_, let db) = $0 { return db == resolvedDB }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableMetadata(id: UUID(), database: resolvedDB)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openTableData(_ tableName: String, database: String? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        if let existing = tabs.first(where: {
            if case .tableData(_, let db, let name) = $0 {
                return name == tableName && db == resolvedDB
            }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableData(id: UUID(), database: resolvedDB, tableName: tableName)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openTableStructure(_ tableName: String, database: String? = nil) {
        let resolvedDB = database ?? activeDatabases.first ?? activeProfile?.databaseName
        if let existing = tabs.first(where: {
            if case .tableStructure(_, let db, let name) = $0 {
                return name == tableName && db == resolvedDB
            }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableStructure(id: UUID(), database: resolvedDB, tableName: tableName)
        tabs.append(tab)
        selectedTabID = tab.id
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

    func recordHistory(sql: String, durationMs: Double, succeeded: Bool, errorMessage: String?, rowCount: Int?) async {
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
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
        try? await profileStore.appendHistory(item)
    }

    func createAndConnectSampleDatabase() async {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("TableForge/Samples", isDirectory: true)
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
        }
    }
}
