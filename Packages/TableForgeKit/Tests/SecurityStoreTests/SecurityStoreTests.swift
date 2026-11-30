import Foundation
import Testing
@testable import SecurityStore
@testable import TableForgeCore

@Suite("SecurityStore Tests")
struct SecurityStoreTests {
    @Test("Persists and loads connection profiles and query history")
    func profileAndHistoryPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_store_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ProfileStore(baseDirectory: tempDir)
        let profile = ConnectionProfile(
            name: "Local Demo",
            kind: .sqlite,
            environment: .production,
            isReadOnly: true,
            filePath: "/tmp/demo.sqlite"
        )
        try await store.saveProfiles([profile])

        let loaded = try await store.loadProfiles()
        #expect(loaded.count == 1)
        #expect(loaded[0].id == profile.id)
        #expect(loaded[0].environment == .production)
        #expect(loaded[0].isReadOnly == true)

        for idx in 0..<5 {
            let item = QueryHistoryItem(
                connectionID: profile.id,
                sql: "SELECT \(idx);",
                durationMs: Double(idx),
                succeeded: true,
                rowCount: 1
            )
            try await store.appendHistory(item, maxEntries: 3)
        }
        let history = try await store.loadHistory()
        #expect(history.count == 3)
        #expect(history[0].sql == "SELECT 4;")

        let saved = SavedQuery(name: "Active Users", sql: "SELECT * FROM users;", folder: "Analytics", connectionID: profile.id)
        try await store.saveSavedQueries([saved])
        let loadedQueries = try await store.loadSavedQueries()
        #expect(loadedQueries.count == 1)
        #expect(loadedQueries[0].name == "Active Users")

        let session = WorkspaceSessionSnapshot(
            connectionID: profile.id,
            tabs: [WorkspaceTabSnapshot(kind: .sqlConsole, title: "Scratch", sqlText: "SELECT 1;")],
            selectedTabIndex: 0
        )
        try await store.saveWorkspaceSessions([session])
        let loadedSessions = try await store.loadWorkspaceSessions()
        #expect(loadedSessions.count == 1)
        #expect(loadedSessions[0].tabs[0].sqlText == "SELECT 1;")

        // FTS5 query history search, audit entries, and masking rules
        let fastFailed = QueryHistoryItem(
            connectionID: profile.id,
            sql: "SELECT * FROM missing_orders WHERE status = 'broken';",
            durationMs: 320.0,
            succeeded: false,
            errorMessage: "no such table: missing_orders"
        )
        try await store.appendHistory(fastFailed, maxEntries: 100)
        let searched = await store.searchHistory(query: "missing_orders", onlyFailed: true, minDurationMs: 200)
        #expect(searched.count == 1)

        let audit = WriteAuditEntry(
            connectionID: profile.id,
            connectionName: profile.name,
            environment: .production,
            database: "main",
            sql: "UPDATE users SET active = 0 WHERE id = 1;",
            affectedRows: 1,
            succeeded: true
        )
        try await store.appendAuditEntry(audit)
        let audits = await store.loadAuditEntries(searchQuery: "UPDATE")
        #expect(audits.count == 1)
        #expect(audits[0].environment == .production)

        try await store.saveMaskingRules([DataMaskingRule(columnPattern: "*secret*", strategy: .hash)])
        let loadedMask = try await store.loadMaskingRules()
        #expect(loadedMask.count == 1)
        #expect(loadedMask[0].strategy == .hash)
    }

    @Test("InMemorySecretStore supports set, get, and delete")
    func secretStoreCRUD() throws {
        let secrets = InMemorySecretStore()
        try secrets.setSecret("s3cr3t", forKey: "conn-1")
        #expect(try secrets.getSecret(forKey: "conn-1") == "s3cr3t")
        try secrets.deleteSecret(forKey: "conn-1")
        #expect(try secrets.getSecret(forKey: "conn-1") == nil)
    }

    @Test("VaultSecretStore encrypts, persists across instances, and deletes cleanly")
    func vaultSecretStorePersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_vault_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let writer = VaultSecretStore(baseDirectory: tempDir)
        try writer.setSecret("my-db-pass!", forKey: "conn-42")
        try writer.setSecret("sk-test-key", forKey: "ai.api_key")

        // Verify ciphertext on disk does not contain plaintext password
        let rawVault = try Data(contentsOf: tempDir.appendingPathComponent("secrets.vault"))
        #expect(!String(decoding: rawVault, as: UTF8.self).contains("my-db-pass!"))

        // Verify new instance reads and decrypts cleanly
        let reader = VaultSecretStore(baseDirectory: tempDir)
        #expect(try reader.getSecret(forKey: "conn-42") == "my-db-pass!")
        #expect(try reader.getSecret(forKey: "ai.api_key") == "sk-test-key")

        try reader.deleteSecret(forKey: "conn-42")
        let readerAfterDelete = VaultSecretStore(baseDirectory: tempDir)
        #expect(try readerAfterDelete.getSecret(forKey: "conn-42") == nil)
        #expect(try readerAfterDelete.getSecret(forKey: "ai.api_key") == "sk-test-key")
    }
}
