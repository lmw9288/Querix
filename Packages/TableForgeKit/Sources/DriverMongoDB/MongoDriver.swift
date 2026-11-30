import CryptoKit
import Foundation
import ForgeLogBridge
import NIOCore
import NIOPosix
import NIOSSL
import TableForgeCore

private final class MongoWireHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let lock = NSLock()
    private var buffer = Data()
    private var waiters: [EventLoopPromise<BSONDocument>] = []

    func enqueueWaiter(_ promise: EventLoopPromise<BSONDocument>) {
        lock.lock()
        waiters.append(promise)
        lock.unlock()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var incoming = unwrapInboundIn(data)
        guard let bytes = incoming.readBytes(length: incoming.readableBytes) else { return }
        lock.lock()
        buffer.append(contentsOf: bytes)

        while !waiters.isEmpty && buffer.count >= 16 {
            let msgLen = Int(BSONCodec.readInt32(buffer, offset: 0))
            guard msgLen >= 16 else {
                buffer.removeAll()
                let pending = waiters
                waiters.removeAll()
                lock.unlock()
                for p in pending { p.fail(DatabaseError.queryFailed("Malformed MongoDB wire packet.")) }
                return
            }
            guard buffer.count >= msgLen else {
                lock.unlock()
                return
            }

            let packet = Data(buffer.prefix(msgLen))
            buffer.removeFirst(msgLen)

            // OP_MSG opcode = 2013; payload begins at offset 20 (16 header + 4 flags), type 0 byte at offset 20, BSON doc at 21.
            let opCode = BSONCodec.readInt32(packet, offset: 12)
            let docOffset = (opCode == 2013 && packet.count > 21 && packet[20] == 0) ? 21 : 36
            let promise = waiters.removeFirst()
            lock.unlock()

            if let decoded = BSONCodec.decodeDocument(from: packet, at: docOffset) {
                promise.succeed(decoded.doc)
            } else {
                promise.fail(DatabaseError.queryFailed("Unable to decode MongoDB BSON response."))
            }
            lock.lock()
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
        for p in pending { p.fail(error) }
    }
}

public struct MongoDriver: DatabaseDriver, Sendable {
    public let kind: DatabaseKind = .mongodb
    public let capabilities = DriverCapabilities(
        supportsMultipleDatabases: true,
        supportsSchemas: false,
        supportsTransactions: false,
        supportsQueryCancellation: false
    )
    public let dialect: any SQLDialect = MongoDialect()

    public init() {}

    public func connect(profile: ConnectionProfile, password: String?) async throws -> any DatabaseConnection {
        try await connect(profile: profile, password: password, sshSecret: nil)
    }

    public func connect(profile: ConnectionProfile, password: String?, sshSecret: String?) async throws -> any DatabaseConnection {
        guard profile.kind == .mongodb else {
            throw DatabaseError.invalidConfiguration("Expected MongoDB profile.")
        }
        let host = (profile.host ?? "127.0.0.1").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw DatabaseError.invalidConfiguration("MongoDB host cannot be empty.")
        }
        let port = profile.port ?? DatabaseKind.mongodb.defaultPort ?? 27017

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
            let handler = MongoWireHandler()
            let tlsConfig = try TLSConfigBuilder.makeConfiguration(for: profile)
            let sslContext = try tlsConfig.map { try NIOSSLContext(configuration: $0) }
            let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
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
            let conn = MongoDriverConnection(profile: profile, channel: channel, handler: handler, tunnel: tunnel)

            _ = try await conn.runCommand([("hello", .int32(1)), ("$db", .string("admin"))])
            if let user = profile.username?.trimmingCharacters(in: .whitespacesAndNewlines),
               !user.isEmpty,
               let pwd = password,
               !pwd.isEmpty {
                try await conn.authenticateSCRAMSHA256(username: user, password: pwd, authDB: "admin")
            }

            AppLogger.shared.info("DriverMongoDB", "Connected to \(profile.name) (\(connectHost):\(connectPort))")
            return conn
        } catch {
            if let tunnel { await tunnel.close() }
            throw DatabaseError.connectionFailed(error.localizedDescription)
        }
    }
}

public actor MongoDriverConnection: DatabaseConnection {
    public let profile: ConnectionProfile
    public let dialect: any SQLDialect = MongoDialect()

    private let channel: Channel
    private let handler: MongoWireHandler
    private var tunnel: SSHTunnel?
    private var requestSeq: Int32 = 1
    private var isClosed = false

    fileprivate init(
        profile: ConnectionProfile,
        channel: Channel,
        handler: MongoWireHandler,
        tunnel: SSHTunnel?
    ) {
        self.profile = profile
        self.channel = channel
        self.handler = handler
        self.tunnel = tunnel
    }

    fileprivate func runCommand(_ command: BSONDocument) async throws -> BSONDocument {
        guard !isClosed, channel.isActive else {
            throw DatabaseError.closed
        }
        let body = BSONCodec.encodeDocument(command)
        let reqID = requestSeq
        requestSeq &+= 1
        let totalLen = Int32(16 + 4 + 1 + body.count)

        var frame = Data()
        appendInt32(totalLen, to: &frame)
        appendInt32(reqID, to: &frame)
        appendInt32(0, to: &frame) // responseTo
        appendInt32(2013, to: &frame) // OP_MSG
        appendInt32(0, to: &frame) // flags
        frame.append(0x00) // section kind 0 (single BSON body)
        frame.append(body)

        var buf = channel.allocator.buffer(capacity: frame.count)
        buf.writeBytes(frame)

        let promise = channel.eventLoop.makePromise(of: BSONDocument.self)
        handler.enqueueWaiter(promise)
        try await channel.writeAndFlush(buf).get()
        let reply = try await promise.futureResult.get()
        if let okVal = reply["ok"]?.doubleOrInt, okVal == 0 {
            let errMsg = reply["errmsg"]?.stringValue ?? "MongoDB command error."
            throw DatabaseError.queryFailed(errMsg)
        }
        return reply
    }

    fileprivate func authenticateSCRAMSHA256(username: String, password: String, authDB: String) async throws {
        let clientNonce = Data((0..<18).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let cleanUser = username.replacingOccurrences(of: "=", with: "=3D").replacingOccurrences(of: ",", with: "=2C")
        let clientFirstBare = "n=\(cleanUser),r=\(clientNonce)"
        let clientFirst = "n,,\(clientFirstBare)"

        let startReply = try await runCommand([
            ("saslStart", .int32(1)),
            ("mechanism", .string("SCRAM-SHA-256")),
            ("payload", .binary(subtype: 0, data: Data(clientFirst.utf8))),
            ("autoAuthorize", .int32(1)),
            ("$db", .string(authDB))
        ])

        guard let convID = startReply["conversationId"],
              case .binary(_, let serverPayloadData) = startReply["payload"],
              let serverFirst = String(data: serverPayloadData, encoding: .utf8) else {
            throw DatabaseError.connectionFailed("Invalid SCRAM-SHA-256 server response.")
        }

        let kv = serverFirst.split(separator: ",").reduce(into: [String: String]()) { acc, part in
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { acc[String(pair[0])] = String(pair[1]) }
        }
        guard let serverNonce = kv["r"],
              serverNonce.hasPrefix(clientNonce),
              let saltB64 = kv["s"],
              let saltData = Data(base64Encoded: saltB64),
              let iterStr = kv["i"],
              let iterations = Int(iterStr) else {
            throw DatabaseError.connectionFailed("Malformed SCRAM-SHA-256 challenge.")
        }

        let saltedPassword = Self.pbkdf2SHA256(password: Data(password.utf8), salt: saltData, iterations: iterations)
        let clientKey = Self.hmacSHA256(key: saltedPassword, message: Data("Client Key".utf8))
        let storedKey = Data(SHA256.hash(data: clientKey))
        let clientFinalWithoutProof = "c=biws,r=\(serverNonce)"
        let authMessage = "\(clientFirstBare),\(serverFirst),\(clientFinalWithoutProof)"
        let clientSignature = Self.hmacSHA256(key: storedKey, message: Data(authMessage.utf8))
        let proof = Data(zip(clientKey, clientSignature).map { $0 ^ $1 }).base64EncodedString()
        let clientFinal = "\(clientFinalWithoutProof),p=\(proof)"

        var contReply = try await runCommand([
            ("saslContinue", .int32(1)),
            ("conversationId", convID),
            ("payload", .binary(subtype: 0, data: Data(clientFinal.utf8))),
            ("$db", .string(authDB))
        ])
        if contReply["done"]?.boolValue != true {
            contReply = try await runCommand([
                ("saslContinue", .int32(1)),
                ("conversationId", convID),
                ("payload", .binary(subtype: 0, data: Data())),
                ("$db", .string(authDB))
            ])
        }
        guard contReply["done"]?.boolValue == true else {
            throw DatabaseError.connectionFailed("SCRAM-SHA-256 authentication did not complete.")
        }
    }

    public func testConnection() async throws {
        _ = try await runCommand([("ping", .int32(1)), ("$db", .string("admin"))])
    }

    public func listDatabases() async throws -> [String] {
        let reply = try await runCommand([("listDatabases", .int32(1)), ("nameOnly", .bool(true)), ("$db", .string("admin"))])
        let dbs = reply["databases"]?.arrayValue ?? []
        return dbs.compactMap { $0.documentValue?["name"]?.stringValue }.sorted()
    }

    public func listObjects(database: String?) async throws -> [DatabaseObjectSummary] {
        let db = database ?? profile.databaseName ?? "test"
        let reply = try await runCommand([("listCollections", .int32(1)), ("$db", .string(db))])
        let firstBatch = reply["cursor"]?.documentValue?["firstBatch"]?.arrayValue ?? []
        return firstBatch.compactMap { item in
            guard let doc = item.documentValue, let name = doc["name"]?.stringValue else { return nil }
            let typeStr = doc["type"]?.stringValue ?? "collection"
            let kind: TableObjectKind = (typeStr == "view") ? .view : .table
            return DatabaseObjectSummary(schema: db, name: name, kind: kind)
        }.sorted { $0.name < $1.name }
    }

    public func listTableMetadata(database: String?) async throws -> [TableMetadataSummary] {
        let db = database ?? profile.databaseName ?? "test"
        let objs = try await listObjects(database: db)
        var list: [TableMetadataSummary] = []
        for obj in objs {
            let countRes = try? await runCommand([("count", .string(obj.name)), ("$db", .string(db))])
            let cnt = countRes?["n"]?.int64Value
            list.append(TableMetadataSummary(
                database: db,
                schema: db,
                name: obj.name,
                kind: obj.kind,
                engine: "WiredTiger",
                rowCountEstimate: cnt
            ))
        }
        return list
    }

    public func listAllColumns(database: String?) async throws -> [String: [ColumnMetadata]] {
        [:]
    }

    public func describeTable(database: String?, table: String) async throws -> TableStructure {
        let db = database ?? profile.databaseName ?? "test"
        let sample = try? await runCommand([
            ("find", .string(table)),
            ("limit", .int32(25)),
            ("$db", .string(db))
        ])
        let docs = sample?["cursor"]?.documentValue?["firstBatch"]?.arrayValue?.compactMap(\.documentValue) ?? []
        var colNames: [String] = []
        var seen = Set<String>()
        for doc in docs {
            for (k, _) in doc where seen.insert(k).inserted {
                colNames.append(k)
            }
        }
        if colNames.isEmpty {
            colNames = ["_id"]
        }
        let cols = colNames.map { name in
            ColumnMetadata(name: name, declaredType: "BSON", isNullable: name != "_id", isPrimaryKey: name == "_id")
        }
        return TableStructure(
            schema: db,
            name: table,
            columns: cols,
            ddl: "// MongoDB Collection: \(db).\(table)\n// Keys discovered from sample documents: \(colNames.joined(separator: ", "))"
        )
    }

    public func fetchTableData(
        database: String?,
        table: String,
        page: PageRequest,
        sort: TableSortOrder?,
        filter: TableFilter?
    ) async throws -> QueryResult {
        let db = database ?? profile.databaseName ?? "test"
        let start = CFAbsoluteTimeGetCurrent()
        var cmd: BSONDocument = [
            ("find", .string(table)),
            ("skip", .int32(Int32(page.offset))),
            ("limit", .int32(Int32(page.limit)))
        ]
        if let sort {
            cmd.append(("sort", .document([(sort.column, .int32(sort.ascending ? 1 : -1))])))
        }
        cmd.append(("$db", .string(db)))

        let reply = try await runCommand(cmd)
        let docs = reply["cursor"]?.documentValue?["firstBatch"]?.arrayValue?.compactMap(\.documentValue) ?? []
        let countReply = try? await runCommand([("count", .string(table)), ("$db", .string(db))])
        let totalCount = countReply?["n"]?.int64Value
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return documentsToQueryResult(docs: docs, elapsedMs: elapsed, executedSQL: "db.\(table).find({})", sourceTable: table, totalCount: totalCount)
    }

    public func execute(sql: String) async throws -> QueryResult {
        let start = CFAbsoluteTimeGetCurrent()
        let trimmed = sql.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
        let db = profile.databaseName ?? "test"

        if trimmed.lowercased() == "show dbs" || trimmed.lowercased() == "show databases" {
            let dbs = try await listDatabases()
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return QueryResult(columns: [ColumnMetadata(name: "database")], rows: dbs.map { [.text($0)] }, executionTimeMs: elapsed, executedSQL: sql)
        }

        if trimmed.lowercased() == "show collections" || trimmed.lowercased() == "show tables" {
            let objs = try await listObjects(database: db)
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return QueryResult(columns: [ColumnMetadata(name: "collection"), ColumnMetadata(name: "type")], rows: objs.map { [.text($0.name), .text($0.kind.rawValue)] }, executionTimeMs: elapsed, executedSQL: sql)
        }

        // JSON command doc directly
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           case .document(var doc) = BSONCodec.encodeFromJSON(obj) {
            if profile.isReadOnly {
                let firstKey = doc.first?.key.lowercased() ?? ""
                if ["insert", "update", "delete", "drop", "create", "findandmodify"].contains(firstKey) {
                    throw DatabaseError.readOnlyConnection
                }
            }
            if doc["$db"] == nil {
                doc.append(("$db", .string(db)))
            }
            let reply = try await runCommand(doc)
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            if let docs = reply["cursor"]?.documentValue?["firstBatch"]?.arrayValue?.compactMap(\.documentValue) {
                return documentsToQueryResult(docs: docs, elapsedMs: elapsed, executedSQL: sql)
            }
            return documentsToQueryResult(docs: [reply], elapsedMs: elapsed, executedSQL: sql)
        }

        // Parse simple shell syntax: db.<collection>.find(<json>) / countDocuments(<json>)
        if trimmed.hasPrefix("db."),
           let dot1 = trimmed.firstIndex(of: "."),
           let restStart = trimmed.index(dot1, offsetBy: 1, limitedBy: trimmed.endIndex),
           let dot2 = trimmed[restStart...].firstIndex(of: "."),
           let parenOpen = trimmed[dot2...].firstIndex(of: "("),
           let parenClose = trimmed.lastIndex(of: ")") {
            let collection = String(trimmed[restStart..<dot2])
            let method = String(trimmed[trimmed.index(after: dot2)..<parenOpen]).lowercased()
            let argRaw = String(trimmed[trimmed.index(after: parenOpen)..<parenClose]).trimmingCharacters(in: .whitespacesAndNewlines)
            let filterDoc: BSONValue = {
                guard !argRaw.isEmpty,
                      let d = argRaw.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: d) else {
                    return .document([])
                }
                return BSONCodec.encodeFromJSON(parsed)
            }()

            if method == "find" {
                let cmd: BSONDocument = [
                    ("find", .string(collection)),
                    ("filter", filterDoc),
                    ("limit", .int32(200)),
                    ("$db", .string(db))
                ]
                let reply = try await runCommand(cmd)
                let docs = reply["cursor"]?.documentValue?["firstBatch"]?.arrayValue?.compactMap(\.documentValue) ?? []
                let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                return documentsToQueryResult(docs: docs, elapsedMs: elapsed, executedSQL: sql, sourceTable: collection)
            } else if method == "count" || method == "countdocuments" {
                let cmd: BSONDocument = [
                    ("count", .string(collection)),
                    ("query", filterDoc),
                    ("$db", .string(db))
                ]
                let reply = try await runCommand(cmd)
                let cnt = reply["n"]?.int64Value ?? 0
                let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                return QueryResult(columns: [ColumnMetadata(name: "count")], rows: [[.integer(cnt)]], executionTimeMs: elapsed, executedSQL: sql)
            }
        }

        throw DatabaseError.queryFailed("MongoDB console expects `show dbs`, `show collections`, `db.<collection>.find({...})`, or a JSON command document `{...}`.")
    }

    public func executeBatch(statements: [String], inTransaction: Bool) async throws -> Int {
        for stmt in statements {
            _ = try await execute(sql: stmt)
        }
        return statements.count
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

    private func documentsToQueryResult(
        docs: [BSONDocument],
        elapsedMs: Double,
        executedSQL: String,
        sourceTable: String? = nil,
        totalCount: Int64? = nil
    ) -> QueryResult {
        var colNames: [String] = []
        var seen = Set<String>()
        for doc in docs {
            for (k, _) in doc where seen.insert(k).inserted {
                colNames.append(k)
            }
        }
        if colNames.isEmpty {
            return QueryResult(columns: [], rows: [], totalRowCount: totalCount, executionTimeMs: elapsedMs, executedSQL: executedSQL, sourceTable: sourceTable)
        }
        let cols = colNames.map { ColumnMetadata(name: $0, declaredType: "BSON", isPrimaryKey: $0 == "_id") }
        let rows: [[CellValue]] = docs.map { doc in
            colNames.map { col in
                doc[col]?.toCellValue() ?? .null
            }
        }
        return QueryResult(
            columns: cols,
            rows: rows,
            totalRowCount: totalCount ?? Int64(rows.count),
            executionTimeMs: elapsedMs,
            executedSQL: executedSQL,
            sourceTable: sourceTable,
            primaryKeyColumns: colNames.contains("_id") ? ["_id"] : []
        )
    }

    private func appendInt32(_ val: Int32, to data: inout Data) {
        var le = val.littleEndian
        data.append(Data(bytes: &le, count: 4))
    }

    private static func hmacSHA256(key: Data, message: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: symKey))
    }

    private static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int) -> Data {
        let prfKey = SymmetricKey(data: password)
        var initial = Data(salt)
        initial.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: initial, using: prfKey))
        var result = u
        for _ in 1..<max(1, iterations) {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: prfKey))
            for i in 0..<result.count {
                result[i] ^= u[i]
            }
        }
        return result
    }
}

private extension BSONValue {
    var doubleOrInt: Double? {
        switch self {
        case .double(let d): return d
        case .int32(let i): return Double(i)
        case .int64(let i): return Double(i)
        default: return nil
        }
    }
}
