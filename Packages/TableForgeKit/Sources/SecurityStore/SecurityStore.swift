import Foundation
import Security
import TableForgeCore

public enum SecurityStoreError: Error, LocalizedError, Sendable {
    case keychainError(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .keychainError(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error: \(status)"
        case .encodingFailed:
            return "Failed to encode or decode credential data."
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
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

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

    public func loadHistory() throws -> [QueryHistoryItem] {
        guard FileManager.default.fileExists(atPath: historyFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: historyFileURL)
        return try decoder.decode([QueryHistoryItem].self, from: data)
    }

    public func appendHistory(_ item: QueryHistoryItem, maxEntries: Int = 200) throws {
        var existing = (try? loadHistory()) ?? []
        existing.insert(item, at: 0)
        if existing.count > maxEntries {
            existing = Array(existing.prefix(maxEntries))
        }
        try ensureDirectoryExists()
        let data = try encoder.encode(existing)
        try data.write(to: historyFileURL, options: .atomic)
    }

    private func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }
}
