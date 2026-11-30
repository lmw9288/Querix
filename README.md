# TableForge

Native macOS database management workspace built with **Swift 6**, **SwiftUI**, and **AppKit** (`NSTableView` + `NSTextView`).

## Architecture

- `Packages/TableForgeKit/` — Modular SwiftPM core package:
  - `TableForgeCore`: Unified driver protocols (`DatabaseDriver`, `DatabaseConnection`, `SQLDialect`), typed `CellValue`, `PendingChangeSet` staged-edit SQL builder, `SQLStatementSplitter`, `SQLSafetyAnalyzer`, `SSHTunnel`, and `ResultExporter`.
  - `DriverSQLite`: Built on system `libsqlite3` (zero external dependencies) with schema introspection, paginated/sorted/filtered queries, transactional batch writes, and `sqlite3_interrupt` cancellation.
  - `DriverPostgres`: Built on `PostgresNIO` with schema/index/FK introspection, SSL/TLS, and SSH tunnel support.
  - `DriverMySQL`: Built on `MySQLNIO` with multi-database switching, schema/index/FK/DDL introspection, SSL/TLS, and SSH tunnel support.
  - `SecurityStore`: `KeychainSecretStore` (`Security.framework`) and `ProfileStore` for connection profiles and query history.
- `TableForgeApp/` — macOS native desktop client:
  - AppKit `NSTableView` data grid (`FastDataGridView`) with dirty-cell highlighting, inline editing, deletion marking, header sorting, and context menus.
  - AppKit `NSTextView` SQL console (`SQLEditorTextView`) with syntax highlighting, `Cmd+Enter` execution, schema-aware autocomplete, and multi-statement results.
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
