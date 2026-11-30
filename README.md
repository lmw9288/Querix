# TableForge

Native macOS database management workspace built with **Swift 6**, **SwiftUI**, and **AppKit** (`NSTableView` + `NSTextView`).

## Architecture

- `Packages/TableForgeKit/` — Modular SwiftPM core package:
  - `TableForgeCore`: Unified driver protocols (`DatabaseDriver`, `DatabaseConnection`, `SQLDialect`), typed `CellValue`, `PendingChangeSet` staged-edit SQL builder, `SQLStatementSplitter`, `SQLSafetyAnalyzer`, `SSHTunnel`, and `ResultExporter`.
  - `DriverSQLite`: Built on system `libsqlite3` (zero external dependencies) with schema introspection, paginated/sorted/filtered queries, transactional batch writes, and `sqlite3_interrupt` cancellation.
  - `DriverPostgres`: Built on `PostgresNIO` with schema/index/FK introspection, SSL/TLS, and SSH tunnel support.
  - `DriverMySQL`: Built on `MySQLNIO` with multi-database switching, schema/index/FK/DDL introspection, SSL/TLS, and SSH tunnel support.
  - `SecurityStore`: `KeychainSecretStore` (`Security.framework`) and `ProfileStore` for connection profiles and query history.
  - `AIAssistant`: Schema-aware NL2SQL and query error/plan diagnosis supporting local Ollama and OpenAI-compatible endpoints (sends schema metadata only, API key stored in Keychain).
- `TableForgeApp/` — macOS native desktop client:
  - AppKit `NSTableView` data grid (`FastDataGridView`) with dirty-cell highlighting, inline editing, deletion marking, header sorting, and context menus.
  - Visual table structure editor (`TableStructureView`) with `ALTER TABLE` preview and interactive ER relationship diagram (`ERDiagramView`).
  - AppKit `NSTextView` SQL console (`SQLEditorTextView`) with syntax highlighting, `Cmd+Enter` execution, schema-aware autocomplete, multi-statement results, and integrated AI assistant drawer.
  - Production environment warning banner, read-only connection lock, and confirmation prompts for `DELETE`/`UPDATE` without `WHERE` or `DROP`/`TRUNCATE`.

## Build & Test

Run core & driver unit tests:
```bash
swift test --disable-sandbox --package-path Packages/TableForgeKit
```

Build the macOS app (regenerate `.xcodeproj` if needed with `xcodegen generate`):
```bash
xcodebuild -project TableForge.xcodeproj -scheme TableForge -configuration Debug -derivedDataPath .derivedData build
```
