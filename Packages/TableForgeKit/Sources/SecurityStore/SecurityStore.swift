import CryptoKit
import Foundation
import Security
import TableForgeCore

public enum SecurityStoreError: Error, LocalizedError, Sendable {
    case keychainError(OSStatus)
    case encodingFailed
    case vaultCorrupted

    public var errorDescription: String? {
        switch self {
        case .keychainError(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error: \(status)"
        case .encodingFailed:
            return "Failed to encode or decode credential data."
        case .vaultCorrupted:
            return "Encrypted credential vault could not be decrypted."
        }
    }
}

public protocol SecretStore: Sendable {
    func setSecret(_ secret: String, forKey key: String) throws
    func getSecret(forKey key: String) throws -> String?
    func deleteSecret(forKey key: String) throws
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func setSecret(_ secret: String, forKey key: String) throws {
        lock.lock()
        storage[key] = secret
        lock.unlock()
    }

    public func getSecret(forKey key: String) throws -> String? {
        lock.lock()
        let value = storage[key]
        lock.unlock()
        return value
    }

    public func deleteSecret(forKey key: String) throws {
        lock.lock()
        storage.removeValue(forKey: key)
        lock.unlock()
    }
}

/// Local AES-256-GCM encrypted credential vault stored with 0600 owner-only permissions.
/// Avoids repeated macOS login keychain ACL password prompts across local/ad-hoc builds.
public final class VaultSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private let baseDirectory: URL
    private let keyFileURL: URL
    private let vaultFileURL: URL
    private var cachedSecrets: [String: String]?

    public init(baseDirectory: URL? = nil) {
        let resolvedDir: URL
        if let baseDirectory {
            resolvedDir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedDir = appSupport.appendingPathComponent("TableForge", isDirectory: true)
        }
        self.baseDirectory = resolvedDir
        self.keyFileURL = resolvedDir.appendingPathComponent(".vault.key")
        self.vaultFileURL = resolvedDir.appendingPathComponent("secrets.vault")
    }

    public func setSecret(_ secret: String, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }

        var secrets = try loadSecretsLocked()
        secrets[key] = secret
        try saveSecretsLocked(secrets)
        cachedSecrets = secrets
    }

    public func getSecret(forKey key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }

        let secrets = try loadSecretsLocked()
        return secrets[key]
    }

    public func deleteSecret(forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }

        var secrets = try loadSecretsLocked()
        if secrets.removeValue(forKey: key) != nil {
            try saveSecretsLocked(secrets)
            cachedSecrets = secrets
        }
    }

    private func loadSecretsLocked() throws -> [String: String] {
        if let cachedSecrets {
            return cachedSecrets
        }
        guard FileManager.default.fileExists(atPath: vaultFileURL.path) else {
            cachedSecrets = [:]
            return [:]
        }

        let key = try loadOrCreateKeyLocked()
        let sealedData = try Data(contentsOf: vaultFileURL)
        let box = try AES.GCM.SealedBox(combined: sealedData)
        let plaintext = try AES.GCM.open(box, using: key)
        let decoded = try JSONDecoder().decode([String: String].self, from: plaintext)
        cachedSecrets = decoded
        return decoded
    }

    private func saveSecretsLocked(_ secrets: [String: String]) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let key = try loadOrCreateKeyLocked()
        let plaintext = try JSONEncoder().encode(secrets)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw SecurityStoreError.vaultCorrupted
        }
        try combined.write(to: vaultFileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultFileURL.path)
    }

    private func loadOrCreateKeyLocked() throws -> SymmetricKey {
        if FileManager.default.fileExists(atPath: keyFileURL.path) {
            let keyData = try Data(contentsOf: keyFileURL)
            guard keyData.count == 32 else {
                throw SecurityStoreError.vaultCorrupted
            }
            return SymmetricKey(data: keyData)
        }

        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }
        try keyData.write(to: keyFileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFileURL.path)
        return key
    }
}

public struct KeychainSecretStore: SecretStore, Sendable {
    public let service: String

    public init(service: String = "com.tableforge.credentials") {
        self.service = service
    }

    public func setSecret(_ secret: String, forKey key: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw SecurityStoreError.encodingFailed
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SecurityStoreError.keychainError(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw SecurityStoreError.keychainError(updateStatus)
        }
    }

    public func getSecret(forKey key: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecurityStoreError.keychainError(status)
        }
        guard let data = item as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw SecurityStoreError.encodingFailed
        }
        return secret
    }

    public func deleteSecret(forKey key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw SecurityStoreError.keychainError(status)
        }
    }
}

public actor ProfileStore {
    private let baseDirectory: URL
    private let profilesFileURL: URL
    private let historyFileURL: URL
    private let savedQueriesFileURL: URL
    private let sessionsFileURL: URL
    private let maskingRulesFileURL: URL
    private let undoSnapshotsFileURL: URL
    private let changeTicketsFileURL: URL
    private let sqlLocalHistoryFileURL: URL
    private let semanticGlossaryFileURL: URL
    private let notebooksFileURL: URL
    private let dashboardTilesFileURL: URL
    private let historyDB: HistorySQLiteStore
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var didMigrateLegacyHistory = false

    public init(baseDirectory: URL? = nil) {
        let resolvedDir: URL
        if let baseDirectory {
            resolvedDir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedDir = appSupport.appendingPathComponent("TableForge", isDirectory: true)
        }
        self.baseDirectory = resolvedDir
        self.profilesFileURL = resolvedDir.appendingPathComponent("connections.json")
        self.historyFileURL = resolvedDir.appendingPathComponent("query_history.json")
        self.savedQueriesFileURL = resolvedDir.appendingPathComponent("saved_queries.json")
        self.sessionsFileURL = resolvedDir.appendingPathComponent("workspace_sessions.json")
        self.maskingRulesFileURL = resolvedDir.appendingPathComponent("masking_rules.json")
        self.undoSnapshotsFileURL = resolvedDir.appendingPathComponent("row_undo_snapshots.json")
        self.changeTicketsFileURL = resolvedDir.appendingPathComponent("change_tickets.json")
        self.sqlLocalHistoryFileURL = resolvedDir.appendingPathComponent("sql_local_history.json")
        self.semanticGlossaryFileURL = resolvedDir.appendingPathComponent("semantic_glossary.json")
        self.notebooksFileURL = resolvedDir.appendingPathComponent("sql_notebooks.json")
        self.dashboardTilesFileURL = resolvedDir.appendingPathComponent("dashboard_tiles.json")
        self.historyDB = HistorySQLiteStore(databaseURL: resolvedDir.appendingPathComponent("history.sqlite"))

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public func loadProfiles() throws -> [ConnectionProfile] {
        guard FileManager.default.fileExists(atPath: profilesFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: profilesFileURL)
        return try decoder.decode([ConnectionProfile].self, from: data)
    }

    public func saveProfiles(_ profiles: [ConnectionProfile]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(profiles)
        try data.write(to: profilesFileURL, options: .atomic)
    }

    private func migrateLegacyJSONHistoryIfNeeded() {
        guard !didMigrateLegacyHistory else { return }
        didMigrateLegacyHistory = true
        guard FileManager.default.fileExists(atPath: historyFileURL.path),
              historyDB.historyCount() == 0,
              let data = try? Data(contentsOf: historyFileURL),
              let legacyItems = try? decoder.decode([QueryHistoryItem].self, from: data) else {
            return
        }
        for item in legacyItems.reversed() {
            historyDB.insertHistory(item, maxEntries: 50_000)
        }
    }

    public func loadHistory() throws -> [QueryHistoryItem] {
        migrateLegacyJSONHistoryIfNeeded()
        return historyDB.fetchHistory(limit: 1000)
    }

    public func searchHistory(
        query: String? = nil,
        connectionID: UUID? = nil,
        onlyFailed: Bool = false,
        minDurationMs: Double? = nil,
        limit: Int = 500
    ) -> [QueryHistoryItem] {
        migrateLegacyJSONHistoryIfNeeded()
        return historyDB.fetchHistory(
            searchQuery: query,
            connectionID: connectionID,
            onlyFailed: onlyFailed,
            minDurationMs: minDurationMs,
            limit: limit
        )
    }

    public func appendHistory(_ item: QueryHistoryItem, maxEntries: Int = 50_000) throws {
        try ensureDirectoryExists()
        migrateLegacyJSONHistoryIfNeeded()
        historyDB.insertHistory(item, maxEntries: maxEntries)
    }

    public func appendAuditEntry(_ entry: WriteAuditEntry) throws {
        try ensureDirectoryExists()
        historyDB.insertAuditEntry(entry)
    }

    public func loadAuditEntries(searchQuery: String? = nil, limit: Int = 500) -> [WriteAuditEntry] {
        historyDB.fetchAuditEntries(searchQuery: searchQuery, limit: limit)
    }

    public func loadMaskingRules() throws -> [DataMaskingRule] {
        guard FileManager.default.fileExists(atPath: maskingRulesFileURL.path) else {
            return DataMaskingEngine.defaultRules
        }
        let data = try Data(contentsOf: maskingRulesFileURL)
        return try decoder.decode([DataMaskingRule].self, from: data)
    }

    public func saveMaskingRules(_ rules: [DataMaskingRule]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(rules)
        try data.write(to: maskingRulesFileURL, options: .atomic)
    }

    public func loadSavedQueries() throws -> [SavedQuery] {
        guard FileManager.default.fileExists(atPath: savedQueriesFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: savedQueriesFileURL)
        return try decoder.decode([SavedQuery].self, from: data)
    }

    public func saveSavedQueries(_ queries: [SavedQuery]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(queries)
        try data.write(to: savedQueriesFileURL, options: .atomic)
    }

    public func loadWorkspaceSessions() throws -> [WorkspaceSessionSnapshot] {
        guard FileManager.default.fileExists(atPath: sessionsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: sessionsFileURL)
        return try decoder.decode([WorkspaceSessionSnapshot].self, from: data)
    }

    public func saveWorkspaceSessions(_ sessions: [WorkspaceSessionSnapshot]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(sessions)
        try data.write(to: sessionsFileURL, options: .atomic)
    }

    public func loadUndoSnapshots() throws -> [RowUndoSnapshot] {
        guard FileManager.default.fileExists(atPath: undoSnapshotsFileURL.path) else { return [] }
        let data = try Data(contentsOf: undoSnapshotsFileURL)
        return try decoder.decode([RowUndoSnapshot].self, from: data)
    }

    public func saveUndoSnapshots(_ snapshots: [RowUndoSnapshot]) throws {
        try ensureDirectoryExists()
        let clipped = Array(snapshots.prefix(100))
        let data = try encoder.encode(clipped)
        try data.write(to: undoSnapshotsFileURL, options: .atomic)
    }

    public func loadChangeTickets() throws -> [ChangeTicket] {
        guard FileManager.default.fileExists(atPath: changeTicketsFileURL.path) else { return [] }
        let data = try Data(contentsOf: changeTicketsFileURL)
        return try decoder.decode([ChangeTicket].self, from: data)
    }

    public func saveChangeTickets(_ tickets: [ChangeTicket]) throws {
        try ensureDirectoryExists()
        let clipped = Array(tickets.prefix(100))
        let data = try encoder.encode(clipped)
        try data.write(to: changeTicketsFileURL, options: .atomic)
    }

    public func loadSQLLocalHistory() throws -> [SQLLocalHistoryEntry] {
        guard FileManager.default.fileExists(atPath: sqlLocalHistoryFileURL.path) else { return [] }
        let data = try Data(contentsOf: sqlLocalHistoryFileURL)
        return try decoder.decode([SQLLocalHistoryEntry].self, from: data)
    }

    public func saveSQLLocalHistory(_ entries: [SQLLocalHistoryEntry]) throws {
        try ensureDirectoryExists()
        let clipped = Array(entries.prefix(500))
        let data = try encoder.encode(clipped)
        try data.write(to: sqlLocalHistoryFileURL, options: .atomic)
    }

    public func loadSemanticGlossary() throws -> [SemanticGlossaryEntry] {
        guard FileManager.default.fileExists(atPath: semanticGlossaryFileURL.path) else { return [] }
        let data = try Data(contentsOf: semanticGlossaryFileURL)
        return try decoder.decode([SemanticGlossaryEntry].self, from: data)
    }

    public func saveSemanticGlossary(_ entries: [SemanticGlossaryEntry]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(entries)
        try data.write(to: semanticGlossaryFileURL, options: .atomic)
    }

    public func loadNotebooks() throws -> [SQLNotebookDocument] {
        guard FileManager.default.fileExists(atPath: notebooksFileURL.path) else { return [] }
        let data = try Data(contentsOf: notebooksFileURL)
        return try decoder.decode([SQLNotebookDocument].self, from: data)
    }

    public func saveNotebooks(_ notebooks: [SQLNotebookDocument]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(notebooks)
        try data.write(to: notebooksFileURL, options: .atomic)
    }

    public func loadDashboardTiles() throws -> [DashboardTile] {
        guard FileManager.default.fileExists(atPath: dashboardTilesFileURL.path) else { return [] }
        let data = try Data(contentsOf: dashboardTilesFileURL)
        return try decoder.decode([DashboardTile].self, from: data)
    }

    public func saveDashboardTiles(_ tiles: [DashboardTile]) throws {
        try ensureDirectoryExists()
        let data = try encoder.encode(tiles)
        try data.write(to: dashboardTilesFileURL, options: .atomic)
    }

    private func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }
}
