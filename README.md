# Querix

Querix is a native macOS database workspace built with Swift 6, SwiftUI, and AppKit.

## Features

- Browse database objects, table structure, indexes, and table metadata.
- Inspect and edit paginated table data with staged changes, SQL previews, and read-only safeguards.
- Run SQL with autocomplete, saved queries, query history, result export, and query-plan tools.
- Compare schemas, view ER diagrams, and inspect database metadata.
- Use the optional AI assistant and local Codex CLI agent.
- Connect to SQLite, PostgreSQL, MySQL, Redis, DuckDB, ClickHouse, and MongoDB.

## Requirements

- macOS 14 or later
- Xcode 16 or later with Swift 6 support
- XcodeGen only if you need to regenerate `Querix.xcodeproj` from `project.yml`

## Build and run

Build the app from the repository root:

```sh
xcodebuild -project Querix.xcodeproj \
  -scheme Querix \
  -configuration Debug \
  -derivedDataPath .derivedData \
  build
```

Open the built app:

```sh
open .derivedData/Build/Products/Debug/Querix.app
```

If the Xcode project needs to be regenerated after changing `project.yml`:

```sh
xcodegen generate
```

Run the Swift package tests:

```sh
swift test --package-path Packages/QuerixKit
```

## Project layout

- `QuerixApp/` — macOS application and native UI.
- `Packages/QuerixKit/Sources/QuerixCore/` — shared database models, SQL helpers, safety rules, and protocols.
- `Packages/QuerixKit/Sources/Driver*/` — database drivers.
- `Packages/QuerixKit/Sources/AIAssistant/` — AI providers, local model discovery, and agent support.
- `Packages/QuerixKit/Sources/SecurityStore/` — local profile, history, and credential storage.

Third-party Swift packages are declared in `Packages/QuerixKit/Package.swift`; resolved versions are recorded in `Packages/QuerixKit/Package.resolved`.

## Local data and logs

Connection profiles, including host, port, database, and username, are stored per user under `~/Library/Application Support/Querix/connections.json`. Passwords and AI API keys are stored in the local AES-256-GCM encrypted vault (`secrets.vault`). The vault key is kept in a separate owner-only file (`.vault.key`) beside the vault; this is file-based encryption and is not backed by the macOS Keychain.

Application logs are written to `~/Library/Logs/Querix/querix.log`. Credential-like values are redacted, but log entries may still contain connection names, hosts, database names, and diagnostic details. Review logs before sharing them.
