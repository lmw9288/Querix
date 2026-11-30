import Foundation
import Logging
import TableForgeCore

public struct ForgeSwiftLogHandler: LogHandler, Sendable {
    public var logLevel: Logger.Level = .debug
    public var metadata: Logger.Metadata = [:]
    private let category: String

    public init(label: String, category: String? = nil) {
        self.category = category ?? label
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        let mappedLevel: LogLevel
        switch event.level {
        case .trace, .debug: mappedLevel = .debug
        case .info, .notice: mappedLevel = .info
        case .warning: mappedLevel = .warning
        case .error, .critical: mappedLevel = .error
        }

        let merged = self.metadata.merging(event.metadata ?? [:]) { _, new in new }
        let metaSuffix: String
        if merged.isEmpty {
            metaSuffix = ""
        } else {
            let pairs = merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            metaSuffix = " [\(pairs)]"
        }

        AppLogger.shared.record(
            level: mappedLevel,
            category: category,
            message: "\(event.message)\(metaSuffix)"
        )
    }
}
