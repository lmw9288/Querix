import Foundation
import ForgeLogBridge
import NIOCore
import NIOPosix
import NIOSSL
import QuerixCore

private enum RESPValue: Sendable {
    case simpleString(String)
    case error(String)
    case integer(Int64)
    case bulkString(Data?)
    case array([RESPValue]?)

    var stringValue: String? {
        switch self {
        case .simpleString(let s): return s
        case .integer(let i): return String(i)
        case .bulkString(let data):
            guard let data else { return nil }
            return String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
        case .error(let e): return "(error) \(e)"
        case .array(let items):
            guard let items else { return nil }
            return items.compactMap(\.stringValue).joined(separator: ", ")
        }
    }

    var int64Value: Int64? {
        switch self {
        case .integer(let i): return i
        case .simpleString(let s): return Int64(s)
        case .bulkString(let d):
            guard let d, let s = String(data: d, encoding: .utf8) else { return nil }
            return Int64(s)
        default:
            return nil
        }
    }

    var arrayItems: [RESPValue] {
        if case .array(let items) = self, let items {
            return items
        }
        return []
    }
}

private enum RESPParseResult {
    case value(RESPValue, nextOffset: Int)
    case incomplete
}

private enum RESPParser {
    static func parse(bytes: [UInt8], offset: Int = 0) -> RESPParseResult {
        guard offset < bytes.count else { return .incomplete }
        let prefix = bytes[offset]
        switch prefix {
        case UInt8(ascii: "+"):
            guard let lineEnd = findCRLF(in: bytes, from: offset + 1) else { return .incomplete }
            let str = String(decoding: bytes[(offset + 1)..<lineEnd], as: UTF8.self)
            return .value(.simpleString(str), nextOffset: lineEnd + 2)

        case UInt8(ascii: "-"):
            guard let lineEnd = findCRLF(in: bytes, from: offset + 1) else { return .incomplete }
            let str = String(decoding: bytes[(offset + 1)..<lineEnd], as: UTF8.self)
            return .value(.error(str), nextOffset: lineEnd + 2)

        case UInt8(ascii: ":"):
            guard let lineEnd = findCRLF(in: bytes, from: offset + 1) else { return .incomplete }
            let str = String(decoding: bytes[(offset + 1)..<lineEnd], as: UTF8.self)
            return .value(.integer(Int64(str) ?? 0), nextOffset: lineEnd + 2)

        case UInt8(ascii: "$"):
            guard let lineEnd = findCRLF(in: bytes, from: offset + 1) else { return .incomplete }
            let lenStr = String(decoding: bytes[(offset + 1)..<lineEnd], as: UTF8.self)
            guard let len = Int(lenStr) else {
                return .value(.error("Invalid RESP bulk length"), nextOffset: lineEnd + 2)
            }
            if len < 0 {
                return .value(.bulkString(nil), nextOffset: lineEnd + 2)
            }
            let dataStart = lineEnd + 2
            let dataEnd = dataStart + len
            guard dataEnd + 2 <= bytes.count else { return .incomplete }
            let data = Data(bytes[dataStart..<dataEnd])
            return .value(.bulkString(data), nextOffset: dataEnd + 2)

        case UInt8(ascii: "*"):
            guard let lineEnd = findCRLF(in: bytes, from: offset + 1) else { return .incomplete }
            let countStr = String(decoding: bytes[(offset + 1)..<lineEnd], as: UTF8.self)
            guard let count = Int(countStr) else {
                return .value(.error("Invalid RESP array count"), nextOffset: lineEnd + 2)
            }
            if count < 0 {
                return .value(.array(nil), nextOffset: lineEnd + 2)
            }
            var items: [RESPValue] = []
            items.reserveCapacity(count)
            var cursor = lineEnd + 2
            for _ in 0..<count {
                switch parse(bytes: bytes, offset: cursor) {
                case .incomplete:
                    return .incomplete
                case .value(let elem, let nextOffset):
                    items.append(elem)
                    cursor = nextOffset
                }
            }
            return .value(.array(items), nextOffset: cursor)

        default:
            guard let lineEnd = findCRLF(in: bytes, from: offset) else { return .incomplete }
            let line = String(decoding: bytes[offset..<lineEnd], as: UTF8.self)
            return .value(.simpleString(line), nextOffset: lineEnd + 2)
        }
    }

    private static func findCRLF(in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + 1 < bytes.count {
            if bytes[i] == 13 && bytes[i + 1] == 10 {
                return i
            }
            i += 1
        }
        return nil
    }

    static func encodeCommand(_ args: [String]) -> ByteBuffer {
        var data = Data()
        data.append(contentsOf: "*\(args.count)\r\n".utf8)
        for arg in args {
            let argData = Data(arg.utf8)
            data.append(contentsOf: "$\(argData.count)\r\n".utf8)
            data.append(argData)
            data.append(contentsOf: "\r\n".utf8)
        }
        var buf = ByteBufferAllocator().buffer(capacity: data.count)
        buf.writeBytes(data)
        return buf
    }
}

private final class RESPClientHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let lock = NSLock()
    private var accumulated: [UInt8] = []
    private var waiters: [EventLoopPromise<RESPValue>] = []

    func enqueueWaiter(promise: EventLoopPromise<RESPValue>) {
        lock.lock()
        waiters.append(promise)
        lock.unlock()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buf = unwrapInboundIn(data)
        guard let bytes = buf.readBytes(length: buf.readableBytes) else { return }
        lock.lock()
        accumulated.append(contentsOf: bytes)
        while !waiters.isEmpty {
            switch RESPParser.parse(bytes: accumulated, offset: 0) {
            case .incomplete:
                lock.unlock()
                return
            case .value(let val, let nextOffset):
                accumulated.removeFirst(nextOffset)
                let promise = waiters.removeFirst()
                lock.unlock()
                promise.succeed(val)
                lock.lock()
            }
        }
        lock.unlock()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        failAll(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        failAll(DatabaseError.closed)
        context.fireChannelInactive()
    }

    private func failAll(_ error: Error) {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for p in pending {
            p.fail(error)
        }
    }
}

public struct RedisDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .redis
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: true,
        supportsSchemas: false,
        supportsTransactions: true,
        supportsQueryCancellation: false
    )
    public let dialect: any SQLDialect = RedisDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password, sshSecret: nil)
    }

    public func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .redis else {
            throw DatabaseError.invalidConfiguration("Expected Redis profile.")
        }
        let host = (profile.host ?? "127.0.0.1").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw DatabaseError.invalidConfiguration("Redis host cannot be empty.")
        }
        let port = profile.port ?? DatabaseKind.redis.defaultPort ?? 6379

        var tunnel: SSHTunnel?
        let connectHost: String
        let connectPort: Int
        if let sshConfig = profile.sshTunnel, sshConfig.isEnabled {
            let opened = try await SSHTunnel.open(
                config: sshConfig,
                remoteHost: host,
                remotePort: port,
                secret: sshSecret
            )
            tunnel = opened
            connectHost = "127.0.0.1"
            connectPort = opened.localPort
        } else {
            connectHost = host
            connectPort = port
        }

        do {
            let handler = RESPClientHandler()
            let tlsConfig = try TLSConfigBuilder.makeConfiguration(for: profile)
            let sslContext = try tlsConfig.map { try NIOSSLContext(configuration: $0) }

            let group = MultiThreadedEventLoopGroup.singleton
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(.seconds(10))
                .channelInitializer { channel in
                    do {
                        if let sslContext {
                            let sslHandler = try NIOSSLClientHandler(context: sslContext, serverHostname: host)
                            try channel.pipeline.syncOperations.addHandler(sslHandler)
                        }
                        try channel.pipeline.syncOperations.addHandler(handler)
                        return channel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }

            let channel = try await bootstrap.connect(host: connectHost, port: connectPort).get()
            let conn = RedisDriverConnection(
                profile: profile,
                channel: channel,
                handler: handler,
                tunnel: tunnel
            )

            if let password, !password.isEmpty {
                let user = (profile.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !user.isEmpty && user.lowercased() != "default" {
                    _ = try await conn.sendCommand(["AUTH", user, password])
                } else {
                    _ = try await conn.sendCommand(["AUTH", password])
                }
            }

            if let dbIdx = Self.parseDBIndex(profile.databaseName), dbIdx > 0 {
                _ = try await conn.sendCommand(["SELECT", String(dbIdx)])
            }
            _ = try await conn.sendCommand(["PING"])

            AppLogger.shared.info("DriverRedis", "Connected to \(profile.name) (\(connectHost):\(connectPort))")
            return conn
        } catch {
            if let tunnel { await tunnel.close() }
            throw DatabaseError.connectionFailed(error.localizedDescription)
        }
    }

    fileprivate static func parseDBIndex(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let n = Int(trimmed) { return n }
        if trimmed.hasPrefix("db"), let n = Int(trimmed.dropFirst(2)) { return n }
        return nil
    }
}

private actor RedisCommandGate {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isLocked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

public struct RedisKeyScanPage: Sendable, Hashable {
    public let cursor: String
    public let keys: [String]

    public init(cursor: String, keys: [String]) {
        self.cursor = cursor
        self.keys = keys
    }
}

public actor RedisDriverConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = RedisDialect()

    private let channel: Channel
    private let handler: RESPClientHandler
    private let commandGate = RedisCommandGate()
    private var tunnel: SSHTunnel?
    private var currentDBIndex: Int = 0
    private var isClosed = false

    private static let readOnlyCommands: Set<String> = [
        "PING", "ECHO", "INFO", "DBSIZE", "KEYS", "SCAN", "TYPE", "TTL", "PTTL",
        "EXISTS", "GET", "MGET", "STRLEN", "GETRANGE",
        "HGET", "HGETALL", "HKEYS", "HVALS", "HLEN", "HEXISTS", "HMGET", "HSCAN",
        "LRANGE", "LLEN", "LINDEX",
        "SMEMBERS", "SCARD", "SISMEMBER", "SSCAN",
        "ZRANGE", "ZREVRANGE", "ZCARD", "ZSCORE", "ZCOUNT", "ZSCAN",
        "SELECT", "CONFIG", "CLIENT", "CLUSTER", "SLOWLOG", "MEMORY"
    ]

    fileprivate init(
        profile: ConnectionProfile,
        channel: Channel,
        handler: RESPClientHandler,
        tunnel: SSHTunnel?
    ) {
        self.profile = profile
        self.channel = channel
        self.handler = handler
        self.tunnel = tunnel
    }

    fileprivate func sendCommand(_ args: [String], database: String? = nil) async throws -> RESPValue {
        await commandGate.acquire()
        do {
            if let dbName = database ?? profile.databaseName,
               let target = RedisDriver.parseDBIndex(dbName),
               target != currentDBIndex {
                _ = try await sendRawCommand(["SELECT", String(target)])
                currentDBIndex = target
            }

            let response = try await sendRawCommand(args)
            if args.first?.uppercased() == "SELECT",
               let requestedDB = args.dropFirst().first,
               let target = Int(requestedDB) {
                currentDBIndex = target
            }
            await commandGate.release()
            return response
        } catch {
            await commandGate.release()
            throw error
        }
    }

    private func sendRawCommand(_ args: [String]) async throws -> RESPValue {
        guard !isClosed, channel.isActive else {
            throw DatabaseError.closed
        }
        let promise = channel.eventLoop.makePromise(of: RESPValue.self)
        handler.enqueueWaiter(promise: promise)
        let buffer = RESPParser.encodeCommand(args)
        try await channel.writeAndFlush(buffer).get()
        let response = try await promise.futureResult.get()
        if case .error(let msg) = response {
            throw DatabaseError.queryFailed(msg)
        }
        return response
    }

    public func testConnection() async throws {
        _ = try await sendCommand(["PING"])
    }

    public func listDatabases() async throws -> [String] {
        var count = 16
        if let resp = try? await sendCommand(["CONFIG", "GET", "databases"]),
           resp.arrayItems.count >= 2,
           let parsed = resp.arrayItems[1].int64Value, parsed > 0 {
            count = min(64, Int(parsed))
        }
        return (0..<count).map { "db\($0)" }
    }

    public func scanKeyPage(
        database: String?,
        cursor: String,
        count: Int = 200,
        matchPattern: String? = nil
    ) async throws -> RedisKeyScanPage {
        let safeCount = min(max(count, 1), 1_000)
        var command = ["SCAN", cursor]
        if let matchPattern, !matchPattern.isEmpty {
            command += ["MATCH", matchPattern]
        }
        command += ["COUNT", String(safeCount)]
        let response = try await sendCommand(command, database: database)
        let items = response.arrayItems
        guard items.count >= 2 else {
            throw DatabaseError.queryFailed("Redis SCAN returned an invalid cursor response.")
        }
        let nextCursor = items[0].stringValue ?? "0"
        let keys = items[1].arrayItems.compactMap(\.stringValue)
        return RedisKeyScanPage(cursor: nextCursor, keys: keys)
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let databaseIndex = RedisDriver.parseDBIndex(database ?? profile.databaseName) ?? 0
        let targetDB = "db\(databaseIndex)"
        let keys = try await scanAllKeys(maxKeys: 500, database: database)
        return keys.map { key in
            DatabaseObjectSummary(
                schema: targetDB,
                name: key,
                kind: .key,
                detail: "KEY"
            )
        }
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let databaseIndex = RedisDriver.parseDBIndex(database ?? profile.databaseName) ?? 0
        let targetDB = "db\(databaseIndex)"
        let keys = try await scanAllKeys(maxKeys: 300, database: database)
        return keys.map { key in
            TableMetadataSummary(
                database: targetDB,
                schema: targetDB,
                name: key,
                kind: .key,
                engine: "Redis KEY",
                rowCountEstimate: nil,
                dataBytes: nil,
                indexBytes: nil,
                totalBytes: nil,
                comment: nil,
                columnCount: nil
            )
        }
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        [:]
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let databaseIndex = RedisDriver.parseDBIndex(database ?? profile.databaseName) ?? 0
        let targetDB = "db\(databaseIndex)"
        let typeName = ((try? await sendCommand(["TYPE", table], database: database).stringValue) ?? "string").lowercased()
        let ttl = (try? await sendCommand(["TTL", table], database: database).int64Value) ?? -1
        let cols: [ColumnMetadata]
        switch typeName {
        case "hash":
            cols = [
                ColumnMetadata(name: "field", declaredType: "TEXT", isNullable: false, isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT", isNullable: true)
            ]
        case "list":
            cols = [
                ColumnMetadata(name: "index", declaredType: "INTEGER", isNullable: false, isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT", isNullable: true)
            ]
        case "zset":
            cols = [
                ColumnMetadata(name: "member", declaredType: "TEXT", isNullable: false, isPrimaryKey: true),
                ColumnMetadata(name: "score", declaredType: "DOUBLE", isNullable: false)
            ]
        case "set":
            cols = [
                ColumnMetadata(name: "member", declaredType: "TEXT", isNullable: false, isPrimaryKey: true)
            ]
        default:
            cols = [
                ColumnMetadata(name: "key", declaredType: "TEXT", isNullable: false, isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT", isNullable: true)
            ]
        }
        let ddl = """
        # Redis Key: \(table)
        # Type: \(typeName.uppercased())
        # Database: \(targetDB)
        # TTL: \(ttl >= 0 ? "\(ttl) seconds" : "No expiry (-1)")
        """
        return TableStructure(
            schema: targetDB,
            name: table,
            columns: cols,
            indexes: [],
            foreignKeys: [],
            ddl: ddl
        )
    }

    public func fetchObjectDefinition(database: String?, object: DatabaseObjectSummary) async throws -> String {
        try await describeTable(database: database, table: object.name).ddl ?? ""
    }

    public func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sort: TableSortOrder?,
        filter: TableFilter?
    ) async throws -> QueryResult {
        let start = CFAbsoluteTimeGetCurrent()
        let typeName = ((try? await sendCommand(["TYPE", table], database: database).stringValue) ?? "none").lowercased()

        let columns: [ColumnMetadata]
        var rows: [[CellValue]] = []
        var totalCount: Int64 = 0

        switch typeName {
        case "string":
            columns = [
                ColumnMetadata(name: "key", declaredType: "TEXT", isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT")
            ]
            let resp = try await sendCommand(["GET", table], database: database)
            if let s = resp.stringValue {
                rows = [[.text(table), .text(s)]]
                totalCount = 1
            }

        case "hash":
            columns = [
                ColumnMetadata(name: "field", declaredType: "TEXT", isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT")
            ]
            totalCount = (try? await sendCommand(["HLEN", table], database: database).int64Value) ?? 0
            rows = try await scanHashPage(table: table, database: database, page: page, totalCount: totalCount)

        case "list":
            columns = [
                ColumnMetadata(name: "index", declaredType: "INTEGER", isPrimaryKey: true),
                ColumnMetadata(name: "value", declaredType: "TEXT")
            ]
            totalCount = (try? await sendCommand(["LLEN", table], database: database).int64Value) ?? 0
            let stop = page.offset + max(0, page.limit - 1)
            let items = try await sendCommand(["LRANGE", table, String(page.offset), String(stop)], database: database).arrayItems
            for (i, item) in items.enumerated() {
                rows.append([.integer(Int64(page.offset + i)), .text(item.stringValue ?? "")])
            }

        case "set":
            columns = [ColumnMetadata(name: "member", declaredType: "TEXT", isPrimaryKey: true)]
            totalCount = (try? await sendCommand(["SCARD", table], database: database).int64Value) ?? 0
            rows = try await scanSetPage(table: table, database: database, page: page, totalCount: totalCount)

        case "zset":
            columns = [
                ColumnMetadata(name: "member", declaredType: "TEXT", isPrimaryKey: true),
                ColumnMetadata(name: "score", declaredType: "DOUBLE")
            ]
            totalCount = (try? await sendCommand(["ZCARD", table], database: database).int64Value) ?? 0
            let stop = page.offset + max(0, page.limit - 1)
            let items = try await sendCommand(["ZRANGE", table, String(page.offset), String(stop), "WITHSCORES"], database: database).arrayItems
            var idx = 0
            while idx + 1 < items.count {
                let member = items[idx].stringValue ?? ""
                let scoreStr = items[idx + 1].stringValue ?? "0"
                let scoreCell: CellValue = Double(scoreStr).map { .real($0) } ?? .text(scoreStr)
                rows.append([.text(member), scoreCell])
                idx += 2
            }

        default:
            columns = [ColumnMetadata(name: "status", declaredType: "TEXT")]
            rows = [[.text("Key does not exist or unsupported type (\(typeName))")]]
        }

        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return QueryResult(
            columns: columns,
            rows: rows,
            totalRowCount: totalCount,
            executionTimeMs: elapsed,
            executedSQL: "TYPE \(table)",
            sourceTable: table,
            primaryKeyColumns: columns.filter(\.isPrimaryKey).map(\.name)
        )
    }

    public func execute(sql: String) async throws -> QueryResult {
        try await execute(sql: sql, database: nil)
    }

    public func execute(sql: String, database: String?) async throws -> QueryResult {
        let start = CFAbsoluteTimeGetCurrent()
        let args = Self.tokenizeCommandLine(sql)
        guard let cmdRaw = args.first else {
            return QueryResult(columns: [], rows: [], executionTimeMs: 0, executedSQL: sql)
        }
        let cmdUpper = cmdRaw.uppercased()
        if profile.isReadOnly && !Self.readOnlyCommands.contains(cmdUpper) {
            throw DatabaseError.readOnlyConnection
        }
        let response = try await sendCommand(args, database: database)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return formatRESPAsQueryResult(response, command: cmdUpper, rawSQL: sql, elapsedMs: elapsed)
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        var executed = 0
        for stmt in statements {
            _ = try await execute(sql: stmt)
            executed += 1
        }
        return executed
    }

    public func cancelCurrentQuery() async {}

    public func close() async {
        isClosed = true
        try? await channel.close().get()
        if let tunnel {
            await tunnel.close()
            self.tunnel = nil
        }
    }

    private func scanAllKeys(maxKeys: Int, database: String?) async throws -> [String] {
        var cursor = "0"
        var keys: [String] = []
        var iterations = 0
        repeat {
            let page = try await scanKeyPage(database: database, cursor: cursor, count: 200)
            cursor = page.cursor
            keys.append(contentsOf: page.keys)
            iterations += 1
        } while cursor != "0" && keys.count < maxKeys && iterations < 20
        return Array(Set(keys)).sorted().prefix(maxKeys).map { $0 }
    }

    private func scanHashPage(
        table: String,
        database: String?,
        page: PageRequest,
        totalCount: Int64
    ) async throws -> [[CellValue]] {
        let offset = max(0, page.offset)
        let limit = max(0, page.limit)
        guard limit > 0, Int64(offset) < totalCount else { return [] }
        let targetCount = offset + limit
        var cursor = "0"
        var seenFields = Set<String>()
        var pageRows: [[CellValue]] = []
        var iterations = 0
        repeat {
            let response = try await sendCommand(["HSCAN", table, cursor, "COUNT", "200"], database: database)
            let items = response.arrayItems
            guard items.count >= 2 else {
                throw DatabaseError.queryFailed("Redis HSCAN returned an invalid cursor response.")
            }
            cursor = items[0].stringValue ?? "0"
            let fieldsAndValues = items[1].arrayItems
            if fieldsAndValues.count >= 2 {
                for index in stride(from: 0, to: fieldsAndValues.count - 1, by: 2) {
                    let field = fieldsAndValues[index].stringValue ?? ""
                    let value = fieldsAndValues[index + 1].stringValue ?? ""
                    guard seenFields.insert(field).inserted else { continue }
                    let position = seenFields.count - 1
                    if position >= offset && position < targetCount {
                        pageRows.append([.text(field), .text(value)])
                    }
                }
            }
            iterations += 1
        } while cursor != "0" && seenFields.count < targetCount && iterations < 10_000
        return pageRows
    }

    private func scanSetPage(
        table: String,
        database: String?,
        page: PageRequest,
        totalCount: Int64
    ) async throws -> [[CellValue]] {
        let offset = max(0, page.offset)
        let limit = max(0, page.limit)
        guard limit > 0, Int64(offset) < totalCount else { return [] }
        let targetCount = offset + limit
        var cursor = "0"
        var seenMembers = Set<String>()
        var pageRows: [[CellValue]] = []
        var iterations = 0
        repeat {
            let response = try await sendCommand(["SSCAN", table, cursor, "COUNT", "200"], database: database)
            let items = response.arrayItems
            guard items.count >= 2 else {
                throw DatabaseError.queryFailed("Redis SSCAN returned an invalid cursor response.")
            }
            cursor = items[0].stringValue ?? "0"
            for item in items[1].arrayItems {
                let member = item.stringValue ?? ""
                guard seenMembers.insert(member).inserted else { continue }
                let position = seenMembers.count - 1
                if position >= offset && position < targetCount {
                    pageRows.append([.text(member)])
                }
            }
            iterations += 1
        } while cursor != "0" && seenMembers.count < targetCount && iterations < 10_000
        return pageRows
    }

    private func slicePage(_ rows: [[CellValue]], page: PageRequest) -> [[CellValue]] {
        guard page.offset < rows.count else { return [] }
        let end = min(rows.count, page.offset + page.limit)
        return Array(rows[page.offset..<end])
    }

    private func formatRESPAsQueryResult(
        _ value: RESPValue,
        command: String,
        rawSQL: String,
        elapsedMs: Double
    ) -> QueryResult {
        switch value {
        case .simpleString(let s):
            return QueryResult(
                columns: [ColumnMetadata(name: "reply", declaredType: "TEXT")],
                rows: [[.text(s)]],
                executionTimeMs: elapsedMs,
                executedSQL: rawSQL
            )
        case .integer(let i):
            return QueryResult(
                columns: [ColumnMetadata(name: "integer", declaredType: "INTEGER")],
                rows: [[.integer(i)]],
                executionTimeMs: elapsedMs,
                executedSQL: rawSQL
            )
        case .bulkString(let data):
            guard let data else {
                return QueryResult(
                    columns: [ColumnMetadata(name: "value", declaredType: "TEXT")],
                    rows: [[.null]],
                    executionTimeMs: elapsedMs,
                    executedSQL: rawSQL
                )
            }
            let text = String(data: data, encoding: .utf8) ?? "<binary \(data.count)B>"
            if command == "INFO" {
                let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.hasPrefix("#") && !$0.isEmpty }
                let rows: [[CellValue]] = lines.map { line in
                    let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                    if parts.count == 2 {
                        return [.text(parts[0]), .text(parts[1])]
                    }
                    return [.text(line), .null]
                }
                return QueryResult(
                    columns: [ColumnMetadata(name: "metric"), ColumnMetadata(name: "value")],
                    rows: rows,
                    executionTimeMs: elapsedMs,
                    executedSQL: rawSQL
                )
            }
            return QueryResult(
                columns: [ColumnMetadata(name: "value", declaredType: "TEXT")],
                rows: [[.text(text)]],
                executionTimeMs: elapsedMs,
                executedSQL: rawSQL
            )
        case .array(let items):
            guard let items else {
                return QueryResult(
                    columns: [ColumnMetadata(name: "items", declaredType: "TEXT")],
                    rows: [[.null]],
                    executionTimeMs: elapsedMs,
                    executedSQL: rawSQL
                )
            }
            if command == "HGETALL" || command == "CONFIG" {
                var rows: [[CellValue]] = []
                var idx = 0
                while idx + 1 < items.count {
                    rows.append([
                        items[idx].stringValue.map { .text($0) } ?? .null,
                        items[idx + 1].stringValue.map { .text($0) } ?? .null
                    ])
                    idx += 2
                }
                return QueryResult(
                    columns: [ColumnMetadata(name: "key"), ColumnMetadata(name: "value")],
                    rows: rows,
                    executionTimeMs: elapsedMs,
                    executedSQL: rawSQL
                )
            }
            let rows: [[CellValue]] = items.enumerated().map { idx, item in
                [.integer(Int64(idx)), item.stringValue.map { .text($0) } ?? .null]
            }
            return QueryResult(
                columns: [
                    ColumnMetadata(name: "index", declaredType: "INTEGER"),
                    ColumnMetadata(name: "value", declaredType: "TEXT")
                ],
                rows: rows,
                executionTimeMs: elapsedMs,
                executedSQL: rawSQL
            )
        case .error(let msg):
            return QueryResult(
                columns: [ColumnMetadata(name: "error", declaredType: "TEXT")],
                rows: [[.text(msg)]],
                executionTimeMs: elapsedMs,
                executedSQL: rawSQL
            )
        }
    }

    private static func tokenizeCommandLine(_ input: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var isEscaped = false

        for ch in input.trimmingCharacters(in: .whitespacesAndNewlines) {
            if isEscaped {
                current.append(ch)
                isEscaped = false
                continue
            }
            if ch == "\\" {
                isEscaped = true
                continue
            }
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    args.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            args.append(current)
        }
        return args
    }
}
