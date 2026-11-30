import Foundation
import Testing
@testable import AIAssistant
@testable import TableForgeCore

@Suite("AIAssistant Tests")
struct AIAssistantTests {
    @Test("Builds schema-only context and extracts SQL from markdown blocks")
    func schemaContextAndExtraction() {
        let context = SchemaPromptBuilder.buildSchemaContext(
            dialectKind: .postgresql,
            databaseName: "app_db",
            columnsByTable: [
                "users": [
                    ColumnMetadata(name: "id", declaredType: "integer", isNullable: false, isPrimaryKey: true),
                    ColumnMetadata(name: "email", declaredType: "text", isNullable: false)
                ]
            ]
        )
        #expect(context.contains("Database Dialect: PostgreSQL"))
        #expect(context.contains("users(id integer PK NOT NULL, email text NOT NULL)"))

        let fenced = """
        Here is your query:
        ```sql
        SELECT id, email FROM users WHERE id > 10;
        ```
        """
        #expect(SchemaPromptBuilder.extractSQL(from: fenced) == "SELECT id, email FROM users WHERE id > 10;")
    }

    @Test("Persists and loads AI configuration")
    func configStorePersistence() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tableforge_ai_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AIConfigStore(baseDirectory: dir)
        let cfg = AIConfiguration(
            preset: .openAICompatible,
            endpointURL: "https://api.example.com/v1/chat/completions",
            model: "gpt-4o-mini"
        )
        try await store.save(cfg)
        let loaded = await store.load()
        #expect(loaded == cfg)
    }
}
