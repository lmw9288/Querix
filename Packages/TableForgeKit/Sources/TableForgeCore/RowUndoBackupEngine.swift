import Foundation

public enum RowUndoBackupEngine {
    public struct MutationTarget: Sendable, Equatable {
        public let verb: String
        public let tableName: String
        public let whereClause: String?
    }

    /// Parses a single-table UPDATE or DELETE statement so rows can be backed up prior to execution.
    public static func parseTarget(from sql: String) -> MutationTarget? {
        let trimmed = sql.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t"))
        let upper = trimmed.uppercased()

        if upper.hasPrefix("DELETE ") {
            guard let fromRange = trimmed.range(of: "\\bFROM\\b", options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            let tail = String(trimmed[fromRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let whereRange = tail.range(of: "\\bWHERE\\b", options: [.regularExpression, .caseInsensitive]) {
                let tblRaw = String(tail[..<whereRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let whereClause = String(tail[whereRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let tbl = cleanTableIdentifier(tblRaw) else { return nil }
                return MutationTarget(verb: "DELETE", tableName: tbl, whereClause: whereClause.isEmpty ? nil : whereClause)
            }
            guard let tbl = cleanTableIdentifier(tail) else { return nil }
            return MutationTarget(verb: "DELETE", tableName: tbl, whereClause: nil)
        }

        if upper.hasPrefix("UPDATE ") {
            guard let setRange = trimmed.range(of: "\\bSET\\b", options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            let afterUpdate = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 6)..<setRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let tbl = cleanTableIdentifier(afterUpdate) else { return nil }
            let afterSet = String(trimmed[setRange.upperBound...])
            if let whereRange = afterSet.range(of: "\\bWHERE\\b", options: [.regularExpression, .caseInsensitive]) {
                let whereClause = String(afterSet[whereRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return MutationTarget(verb: "UPDATE", tableName: tbl, whereClause: whereClause.isEmpty ? nil : whereClause)
            }
            return MutationTarget(verb: "UPDATE", tableName: tbl, whereClause: nil)
        }

        return nil
    }

    public static func buildBackupSelectSQL(
        target: MutationTarget,
        schema: String?,
        dialect: any SQLDialect,
        maxRows: Int = 5_000
    ) -> String {
        let qualified = dialect.qualifiedTableName(table: target.tableName, schema: schema)
        var sql = "SELECT * FROM \(qualified)"
        if let whereClause = target.whereClause, !whereClause.isEmpty {
            sql += " WHERE \(whereClause)"
        }
        sql += " LIMIT \(max(1, maxRows));"
        return sql
    }

    public static func buildRestoreSQL(
        target: MutationTarget,
        schema: String?,
        result: QueryResult,
        primaryKeys: [String],
        dialect: any SQLDialect
    ) -> String {
        guard !result.rows.isEmpty, !result.columns.isEmpty else {
            return "-- No affected rows were captured prior to execution."
        }
        if target.verb == "DELETE" {
            return ResultExporter.exportSQLInsert(
                result: result,
                tableName: target.tableName,
                dialect: dialect
            )
        }
        // UPDATE -> generate exact UPDATE statements restoring every previous column value by PK (or full row match).
        return ResultExporter.exportSQLUpdate(
            result: result,
            tableName: target.tableName,
            primaryKeys: primaryKeys,
            dialect: dialect
        )
    }

    public static func captureSnapshotIfApplicable(
        connection: any DatabaseConnection,
        connectionID: UUID,
        connectionName: String,
        database: String?,
        sql: String,
        maxBackupRows: Int = 2_000
    ) async -> RowUndoSnapshot? {
        guard connection.profile.kind != .redis && connection.profile.kind != .mongodb,
              let target = parseTarget(from: sql) else {
            return nil
        }

        let schema: String? = (connection.profile.kind == .mysql) ? database : nil
        let backupSQL = buildBackupSelectSQL(target: target, schema: schema, dialect: connection.dialect, maxRows: maxBackupRows)
        guard let backupResult = try? await connection.execute(sql: backupSQL),
              !backupResult.rows.isEmpty else {
            return nil
        }

        let structure = try? await connection.describeTable(database: database, table: target.tableName)
        let pkCols = structure?.columns.filter(\.isPrimaryKey).map(\.name) ?? []
        let restoreSQL = buildRestoreSQL(
            target: target,
            schema: schema,
            result: backupResult,
            primaryKeys: pkCols,
            dialect: connection.dialect
        )

        return RowUndoSnapshot(
            connectionID: connectionID,
            connectionName: connectionName,
            database: database,
            tableName: target.tableName,
            originalSQL: sql,
            operationVerb: target.verb,
            columns: backupResult.columns,
            rows: backupResult.rows,
            primaryKeys: pkCols,
            restoreSQL: restoreSQL
        )
    }

    private static func cleanTableIdentifier(_ raw: String) -> String? {
        let firstToken = raw
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        guard !firstToken.isEmpty, !firstToken.contains(",") else { return nil }
        let parts = firstToken.split(separator: ".").last.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"`[]"))
        }
        return (parts?.isEmpty == false) ? parts : nil
    }
}
