import Foundation

public struct SSHConfigHostEntry: Identifiable, Sendable, Hashable {
    public var id: String { alias }
    public var alias: String
    public var hostName: String
    public var port: Int
    public var username: String
    public var identityFile: String?
    public var proxyJump: String?

    public init(
        alias: String,
        hostName: String,
        port: Int = 22,
        username: String = "",
        identityFile: String? = nil,
        proxyJump: String? = nil
    ) {
        self.alias = alias
        self.hostName = hostName
        self.port = port
        self.username = username
        self.identityFile = identityFile
        self.proxyJump = proxyJump
    }
}

public enum SSHConfigParser {
    public static func loadDefaultEntries() -> [SSHConfigHostEntry] {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let content = try? String(contentsOf: path, encoding: .utf8) else { return [] }
        return parse(content)
    }

    public static func parse(_ content: String) -> [SSHConfigHostEntry] {
        var entries: [SSHConfigHostEntry] = []
        var currentAlias: String?
        var hostName = ""
        var port = 22
        var username = ""
        var identityFile: String?
        var proxyJump: String?

        func flush() {
            guard let alias = currentAlias, !alias.contains("*"), !alias.isEmpty else { return }
            let resolvedHost = hostName.isEmpty ? alias : hostName
            entries.append(
                SSHConfigHostEntry(
                    alias: alias,
                    hostName: resolvedHost,
                    port: port,
                    username: username,
                    identityFile: identityFile,
                    proxyJump: proxyJump
                )
            )
        }

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))

            switch key {
            case "host":
                flush()
                currentAlias = value.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
                hostName = ""
                port = 22
                username = ""
                identityFile = nil
                proxyJump = nil
            case "hostname":
                hostName = value
            case "port":
                port = Int(value) ?? 22
            case "user":
                username = value
            case "identityfile":
                identityFile = value
            case "proxyjump":
                proxyJump = value
            default:
                break
            }
        }
        flush()
        return entries
    }
}

public struct ConnectionBundle: Codable, Sendable, Hashable {
    public var version: Int
    public var exportedAt: Date
    public var connections: [ConnectionProfile]

    public init(version: Int = 1, exportedAt: Date = Date(), connections: [ConnectionProfile]) {
        self.version = version
        self.exportedAt = exportedAt
        self.connections = connections
    }
}

public enum ConnectionBundleCodec {
    public static func encodeBundle(profiles: [ConnectionProfile]) throws -> Data {
        let bundle = ConnectionBundle(connections: profiles)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(bundle)
    }

    public static func decodeProfiles(from data: Data) throws -> [ConnectionProfile] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let bundle = try? dec.decode(ConnectionBundle.self, from: data) {
            return bundle.connections.map(regeneratingIDIfNeeded)
        }
        if let array = try? dec.decode([ConnectionProfile].self, from: data) {
            return array.map(regeneratingIDIfNeeded)
        }
        if let text = String(data: data, encoding: .utf8) {
            let uris = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .compactMap { line -> ConnectionProfile? in
                    guard let parsed = ParsedConnectionURI.parse(line) else { return nil }
                    return ConnectionProfile(
                        name: parsed.kind.isFileBased
                            ? URL(fileURLWithPath: parsed.filePath ?? "database.sqlite").lastPathComponent
                            : "\(parsed.kind.displayName) (\(parsed.host ?? "localhost"))",
                        kind: parsed.kind,
                        filePath: parsed.filePath,
                        host: parsed.host,
                        port: parsed.port,
                        databaseName: parsed.database,
                        selectedDatabases: parsed.database.map { [$0] } ?? [],
                        username: parsed.username,
                        useSSL: parsed.useSSL
                    )
                }
            if !uris.isEmpty { return uris }
        }
        throw DatabaseError.invalidConfiguration("Unrecognized connection bundle format. Expected TableForge JSON or connection URIs.")
    }

    private static func regeneratingIDIfNeeded(_ profile: ConnectionProfile) -> ConnectionProfile {
        var copy = profile
        copy.id = UUID()
        copy.updatedAt = Date()
        return copy
    }
}
