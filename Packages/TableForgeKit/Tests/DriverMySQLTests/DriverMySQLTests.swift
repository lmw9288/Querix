import Foundation
import Testing
@testable import DriverMySQL
@testable import TableForgeCore

@Suite("DriverMySQL Tests")
struct DriverMySQLTests {
    @Test("MySQLDialect quotes identifiers and formats literals")
    func dialectFormatting() {
        let dialect = MySQLDialect()
        #expect(dialect.quoteIdentifier("my`col") == "`my``col`")
        #expect(dialect.formatLiteral(.text("a\\b'c")) == "'a\\\\b''c'")
        #expect(dialect.formatLiteral(.blob(Data([0xDE, 0xAD]))) == "X'DEAD'")
    }
}
