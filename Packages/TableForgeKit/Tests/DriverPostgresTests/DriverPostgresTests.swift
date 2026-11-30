import Testing
@testable import DriverPostgres
@testable import TableForgeCore

@Suite("DriverPostgres Tests")
struct DriverPostgresTests {
    @Test("PostgresDialect quotes identifiers and formats literals")
    func dialectFormatting() {
        let dialect = PostgresDialect()
        #expect(dialect.quoteIdentifier("my\"col") == "\"my\"\"col\"")
        #expect(dialect.formatLiteral(.boolean(true)) == "TRUE")
        #expect(dialect.formatLiteral(.text("a'b")) == "'a''b'")
    }
}
