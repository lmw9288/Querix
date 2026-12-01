import Foundation
import os

public enum LogLevel: String, Codable, CaseIterable, Sendable, Comparable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct LogEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: LogLevel,
        category: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }

    public func formattedLine(using formatter: ISO8601DateFormatter) -> String {
        "[\(formatter.string(from: timestamp))] [\(level.rawValue)] [\(category)] \(message)"
    }
}

public final class AppLogger: @unchecked Sendable {
    public static let shared = AppLogger()

    public let logFileURL: URL
    private let maxFileBytes: UInt64
    private let maxMemoryEntries: Int
    private let lock = NSLock()
    private let osLogger = os.Logger(subsystem: "com.querix.app", category: "Querix")
    private let dateFormatter: ISO8601DateFormatter

    private var entries: [LogEntry] = []

    public init(
        logFileURL: URL? = nil,
        maxFileBytes: UInt64 = 2 * 1024 * 1024,
        maxMemoryEntries: Int = 1000
    ) {
        if let logFileURL {
            self.logFileURL = logFileURL
        } else {
            let logsDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Logs/Querix", isDirectory: true)
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("QuerixLogs", isDirectory: true)
            self.logFileURL = logsDir.appendingPathComponent("querix.log")
        }
        self.maxFileBytes = maxFileBytes
        self.maxMemoryEntries = maxMemoryEntries

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
    }

    public func debug(_ category: String, _ message: String) {
        record(level: .debug, category: category, message: message)
    }

    public func info(_ category: String, _ message: String) {
        record(level: .info, category: category, message: message)
    }

    public func warning(_ category: String, _ message: String) {
        record(level: .warning, category: category, message: message)
    }

    public func error(_ category: String, _ message: String) {
        record(level: .error, category: category, message: message)
    }

    public func record(level: LogLevel, category: String, message: String) {
        let safeMessage = Self.redactSensitiveValues(in: message)
        let entry = LogEntry(level: level, category: category, message: safeMessage)
        let line = entry.formattedLine(using: dateFormatter)

        switch level {
        case .debug:
            osLogger.debug("[\(category, privacy: .private)] \(safeMessage, privacy: .private)")
        case .info:
            osLogger.info("[\(category, privacy: .private)] \(safeMessage, privacy: .private)")
        case .warning:
            osLogger.warning("[\(category, privacy: .private)] \(safeMessage, privacy: .private)")
        case .error:
            osLogger.error("[\(category, privacy: .private)] \(safeMessage, privacy: .private)")
        }

        lock.lock()
        defer { lock.unlock() }

        entries.append(entry)
        if entries.count > maxMemoryEntries {
            entries.removeFirst(entries.count - maxMemoryEntries)
        }
        appendLineToDiskLocked(line + "\n")
    }

    public func recentEntries(minimumLevel: LogLevel = .debug) -> [LogEntry] {
        lock.lock()
        defer { lock.unlock() }

        var merged: [String: LogEntry] = [:]
        for entry in readPersistedEntriesLocked() + entries {
            merged[entry.formattedLine(using: dateFormatter)] = entry
        }
        let recent = merged.values.sorted { $0.timestamp < $1.timestamp }
        let bounded = Array(recent.suffix(maxMemoryEntries))
        return minimumLevel == .debug ? bounded : bounded.filter { $0.level >= minimumLevel }
    }

    public func readLogFileText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return [logFileURL.appendingPathExtension("1"), logFileURL]
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined()
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        try? FileManager.default.removeItem(at: logFileURL)
        let rotatedURL = logFileURL.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: rotatedURL)
    }

    private func readPersistedEntriesLocked() -> [LogEntry] {
        var persistedEntries: [LogEntry] = []
        for url in [logFileURL.appendingPathExtension("1"), logFileURL] {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            persistedEntries.append(contentsOf: text.split(whereSeparator: \.isNewline).compactMap {
                parsePersistedLine(String($0))
            })
        }
        return persistedEntries
    }

    private func parsePersistedLine(_ line: String) -> LogEntry? {
        let parts = line.components(separatedBy: "] ")
        guard parts.count >= 4,
              parts[0].hasPrefix("["),
              parts[1].hasPrefix("["),
              parts[2].hasPrefix("[") else { return nil }

        let timestampText = String(parts[0].dropFirst())
        let levelText = String(parts[1].dropFirst())
        let category = String(parts[2].dropFirst())
        let message = parts.dropFirst(3).joined(separator: "] ")
        guard let timestamp = dateFormatter.date(from: timestampText),
              let level = LogLevel(rawValue: levelText) else { return nil }
        return LogEntry(timestamp: timestamp, level: level, category: category, message: message)
    }

    private static func redactSensitiveValues(in message: String) -> String {
        let patterns: [(String, String)] = [
            (#"(?i)(["']?(?:password|passwd|pwd|secret|token|api[_-]?key)["']?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;]+)"#, "$1[REDACTED]"),
            (#"(?i)(\b[a-z][a-z0-9+.-]*://[^/\s:@]+:)[^@\s/]+(@)"#, "$1[REDACTED]$2")
        ]
        return patterns.reduce(message) { value, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern.0) else { return value }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return regex.stringByReplacingMatches(in: value, range: range, withTemplate: pattern.1)
        }
    }

    private func appendLineToDiskLocked(_ line: String) {
        let dir = logFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        rotateIfNeededLocked()

        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logFileURL.path) {
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: logFileURL, options: .atomic)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFileURL.path)
    }

    private func rotateIfNeededLocked() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
              let size = attrs[.size] as? UInt64,
              size >= maxFileBytes else {
            return
        }
        let backupURL = logFileURL.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: logFileURL, to: backupURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
    }
}
