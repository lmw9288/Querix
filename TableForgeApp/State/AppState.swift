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
    case tableData(id: UUID, tableName: String)
    case tableStructure(id: UUID, tableName: String)
    case sqlConsole(id: UUID, title: String)
    case erDiagram(id: UUID)

    var id: UUID {
        switch self {
        case .tableData(let id, _),
             .tableStructure(let id, _),
             .sqlConsole(let id, _),
             .erDiagram(let id):
            return id
        }
    }

    var title: String {
        switch self {
        case .tableData(_, let tableName): return tableName
        case .tableStructure(_, let tableName): return "\(tableName) (Schema)"
        case .sqlConsole(_, let title): return title
        case .erDiagram: return "ER Diagram"
        }
    }

    var iconName: String {
        switch self {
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

@MainActor
@Observable
final class AppState {
    var profiles: [ConnectionProfile] = []
    var activeProfile: ConnectionProfile?
    var activeConnection: (any DatabaseConnection)?
    var availableDatabases: [String] = []
    var objects: [DatabaseObjectSummary] = []
    var cachedColumnsByTable: [String: [ColumnMetadata]] = [:]
    var history: [QueryHistoryItem] = []

    var tabs: [WorkspaceTabKind] = []
    var selectedTabID: UUID?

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

    private func filterObjects(kind: TableObjectKind) -> [DatabaseObjectSummary] {
        let base = objects.filter { $0.kind == kind }
        let query = sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(query) }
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
            do {
                availableDatabases = try await conn.listDatabases()
            } catch {
                AppLogger.shared.warning("AppState", "listDatabases skipped: \(error.localizedDescription)")
                availableDatabases = []
            }
            statusMessage = "Connected to \(profile.name)"
            AppLogger.shared.info("AppState", "Connected to '\(profile.name)'")
            await refreshSchema()

            if tabs.isEmpty {
                openNewSQLConsole()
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
        if let conn = activeConnection {
            await conn.close()
        }
        activeConnection = nil
        activeProfile = nil
        availableDatabases = []
        objects = []
        cachedColumnsByTable = [:]
        tabs = []
        selectedTabID = nil
    }

    func switchDatabase(to databaseName: String) async {
        guard var profile = activeProfile else { return }
        guard profile.databaseName != databaseName else { return }
        profile.databaseName = databaseName
        await connect(to: profile)
    }

    func refreshSchema() async {
        guard let conn = activeConnection else { return }
        isLoadingSchema = true
        defer { isLoadingSchema = false }

        do {
            let fetched = try await conn.listObjects(database: activeProfile?.databaseName)
            objects = fetched
            cachedColumnsByTable = (try? await conn.listAllColumns(database: activeProfile?.databaseName)) ?? [:]
        } catch {
            AppLogger.shared.error("AppState", "refreshSchema failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func openTableData(_ tableName: String) {
        if let existing = tabs.first(where: {
            if case .tableData(_, let name) = $0 { return name == tableName }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableData(id: UUID(), tableName: tableName)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openTableStructure(_ tableName: String) {
        if let existing = tabs.first(where: {
            if case .tableStructure(_, let name) = $0 { return name == tableName }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.tableStructure(id: UUID(), tableName: tableName)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func openNewSQLConsole(initialTitle: String? = nil, initialSQL: String? = nil) {
        let id = UUID()
        let title = initialTitle ?? "Query \(consoleCounter)"
        consoleCounter += 1
        if let initialSQL {
            initialSQLByConsoleID[id] = initialSQL
        }
        let tab = WorkspaceTabKind.sqlConsole(id: id, title: title)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func closeSelectedTab() {
        guard let selectedTabID else { return }
        closeTab(selectedTabID)
    }

    func openERDiagram() {
        if let existing = tabs.first(where: {
            if case .erDiagram = $0 { return true }
            return false
        }) {
            selectedTabID = existing.id
            return
        }
        let tab = WorkspaceTabKind.erDiagram(id: UUID())
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if selectedTabID == id {
            if tabs.indices.contains(index) {
                selectedTabID = tabs[index].id
            } else {
                selectedTabID = tabs.last?.id
            }
        }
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
