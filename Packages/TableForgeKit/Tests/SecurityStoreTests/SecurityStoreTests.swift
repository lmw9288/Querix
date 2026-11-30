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
    }

    @Test("InMemorySecretStore supports set, get, and delete")
    func secretStoreCRUD() throws {
        let secrets = InMemorySecretStore()
        try secrets.setSecret("s3cr3t", forKey: "conn-1")
        #expect(try secrets.getSecret(forKey: "conn-1") == "s3cr3t")
        try secrets.deleteSecret(forKey: "conn-1")
        #expect(try secrets.getSecret(forKey: "conn-1") == nil)
    }
}
