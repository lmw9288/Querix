import Foundation
import MySQLNIO
import NIOCore
import Testing
@testable import DriverMySQL
@testable import QuerixCore

@Suite("DriverMySQL Tests")
struct DriverMySQLTests {
    @Test("MySQLDialect quotes identifiers and formats literals")
    func dialectFormatting() {
        let dialect = MySQLDialect()
        #expect(dialect.quoteIdentifier("my`col") == "`my``col`")
        #expect(dialect.formatLiteral(.text("a\\b'c")) == "'a\\\\b''c'")
        #expect(dialect.formatLiteral(.blob(Data([0xDE, 0xAD]))) == "X'DEAD'")

        let containsExpr = dialect.buildConditionExpression(
            TableFilterCondition(column: "third_party_host", op: .contains, value: "249")
        )
        #expect(containsExpr == "CAST(`third_party_host` AS CHAR) LIKE '%249%' ESCAPE '!'")

        let specialExpr = dialect.buildConditionExpression(
            TableFilterCondition(column: "third_party_host", op: .startsWith, value: "100%_!\\")
        )
        #expect(specialExpr == "CAST(`third_party_host` AS CHAR) LIKE '100!%!_!!\\\\%' ESCAPE '!'")
    }

    @Test("SafeMySQLTextQueryCommand handles legacy EOF and collations > 255")
    func safeTextQueryCommandHandlesLegacyEOFAndHighCollation() throws {
        let cmd = SafeMySQLTextQueryCommand(sql: "SELECT 1;")
        let capabilities: MySQLProtocol.CapabilityFlags = [.CLIENT_PROTOCOL_41] // No CLIENT_DEPRECATE_EOF

        // 1. Column count = 1
        var colCountBuf = ByteBufferAllocator().buffer(capacity: 1)
        colCountBuf.writeInteger(UInt8(1))
        var colCountPacket = MySQLPacket(payload: colCountBuf)
        _ = try cmd.handle(packet: &colCountPacket, capabilities: capabilities)
        if case .columns(let remaining, let expectingEOF) = cmd.state {
            #expect(remaining == 1 && expectingEOF)
        } else {
            Issue.record("Expected .columns state")
        }

        // 2. ColumnDefinition41 with collation ID > 255 (high byte = 0x01, e.g. utf8mb4_0900_bin = 309)
        var colDefBuf = ByteBufferAllocator().buffer(capacity: 64)
        func writeLenEncStr(_ str: String, into buf: inout ByteBuffer) {
            let bytes = Array(str.utf8)
            buf.writeInteger(UInt8(bytes.count))
            buf.writeBytes(bytes)
        }
        writeLenEncStr("def", into: &colDefBuf)
        writeLenEncStr("brc20swap", into: &colDefBuf)
        writeLenEncStr("t", into: &colDefBuf)
        writeLenEncStr("t", into: &colDefBuf)
        writeLenEncStr("val", into: &colDefBuf)
        writeLenEncStr("val", into: &colDefBuf)
        colDefBuf.writeInteger(UInt8(0x0c)) // fixed length
        colDefBuf.writeInteger(UInt8(53))   // low byte of 309
        colDefBuf.writeInteger(UInt8(1))    // high byte of 309 (non-zero!)
        colDefBuf.writeInteger(UInt32(255), endianness: .little)
        colDefBuf.writeInteger(UInt8(0xFD)) // VAR_STRING
        colDefBuf.writeInteger(UInt16(0), endianness: .little)
        colDefBuf.writeInteger(UInt8(0))    // decimals
        colDefBuf.writeInteger(UInt16(0))   // filler
        var colDefPacket = MySQLPacket(payload: colDefBuf)
        _ = try cmd.handle(packet: &colDefPacket, capabilities: capabilities)
        #expect(cmd.columns.count == 1)
        #expect(cmd.columns[0].name == "val")
        if case .columnsEOF = cmd.state {} else {
            Issue.record("Expected .columnsEOF state")
        }

        // 3. Intermediate EOF packet after columns (because CLIENT_DEPRECATE_EOF is NOT set)
        var eofBuf1 = ByteBufferAllocator().buffer(capacity: 5)
        eofBuf1.writeBytes([0xFE, 0x00, 0x00, 0x02, 0x00])
        var eofPacket1 = MySQLPacket(payload: eofBuf1)
        _ = try cmd.handle(packet: &eofPacket1, capabilities: capabilities)
        if case .rows = cmd.state {} else {
            Issue.record("Expected .rows state")
        }

        // 4. Text row packet: "hello"
        var rowBuf = ByteBufferAllocator().buffer(capacity: 8)
        writeLenEncStr("hello", into: &rowBuf)
        var rowPacket = MySQLPacket(payload: rowBuf)
        _ = try cmd.handle(packet: &rowPacket, capabilities: capabilities)
        #expect(cmd.rows.count == 1)

        // 5. Final EOF packet
        var eofBuf2 = ByteBufferAllocator().buffer(capacity: 5)
        eofBuf2.writeBytes([0xFE, 0x00, 0x00, 0x02, 0x00])
        var eofPacket2 = MySQLPacket(payload: eofBuf2)
        _ = try cmd.handle(packet: &eofPacket2, capabilities: capabilities)
        if case .done = cmd.state {} else {
            Issue.record("Expected .done state")
        }
        #expect(cmd.rows.first?.column("val")?.string == "hello")
    }
}
