import Foundation
import CryptoKit

public enum DetectedCellSourceKind: String, Sendable, Hashable {
    case nullValue = "NULL"
    case unixSeconds = "Unix Timestamp (s)"
    case unixMilliseconds = "Unix Timestamp (ms)"
    case unixMicroseconds = "Unix Timestamp (µs)"
    case unixNanoseconds = "Unix Timestamp (ns)"
    case iso8601 = "ISO 8601 DateTime"
    case sqlDateTime = "Date / DateTime"
    case jsonObject = "JSON Object"
    case jsonArray = "JSON Array"
    case escapedJSON = "Escaped JSON"
    case jwt = "JWT Token"
    case base64 = "Base64"
    case hex = "Hex"
    case blob = "Binary BLOB"
    case url = "URL"
    case urlEncoded = "URL Encoded"
    case uuid = "UUID"
    case booleanValue = "Boolean"
    case integer = "Integer"
    case decimal = "Decimal"
    case plainText = "Text"
}

public struct CellTransformTarget: Sendable, Hashable, Identifiable {
    public let id: String
    public let category: String
    public let title: String
    public let targetValue: CellValue
    public let previewText: String

    public init(
        id: String,
        category: String,
        title: String,
        targetValue: CellValue,
        previewText: String? = nil
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.targetValue = targetValue
        self.previewText = previewText ?? targetValue.displayText
    }
}

public struct CellTransformAnalysis: Sendable, Hashable {
    public let sourceValue: CellValue
    public let primaryKind: DetectedCellSourceKind
    public let detectedKinds: [DetectedCellSourceKind]
    public let summary: String
    public let targets: [CellTransformTarget]
}

public enum CellDataTransformer {
    public static func analyze(_ value: CellValue, columnHintType: String? = nil) -> CellTransformAnalysis {
        var detected: [DetectedCellSourceKind] = []
        var targets: [CellTransformTarget] = []
        var seenTargetIDs: Set<String> = []
        var summaries: [String] = []

        func addTarget(_ target: CellTransformTarget) {
            if seenTargetIDs.insert(target.id).inserted {
                targets.append(target)
            }
        }

        switch value {
        case .null:
            let now = Date()
            let iso = formatISO8601(now, utc: true)
            let local = formatLocalDateTime(now)
            let uuid = UUID().uuidString.lowercased()
            addTarget(CellTransformTarget(id: "gen.now.iso", category: "Generator", title: "Current ISO 8601 (UTC)", targetValue: .text(iso)))
            addTarget(CellTransformTarget(id: "gen.now.local", category: "Generator", title: "Current Local DateTime", targetValue: .text(local)))
            addTarget(CellTransformTarget(id: "gen.now.unix_s", category: "Generator", title: "Current Unix (s)", targetValue: .integer(Int64(now.timeIntervalSince1970))))
            addTarget(CellTransformTarget(id: "gen.now.unix_ms", category: "Generator", title: "Current Unix (ms)", targetValue: .integer(Int64(now.timeIntervalSince1970 * 1000))))
            addTarget(CellTransformTarget(id: "gen.uuid", category: "Generator", title: "New UUID", targetValue: .text(uuid)))
            addTarget(CellTransformTarget(id: "gen.empty", category: "Text", title: "Empty String (\"\")", targetValue: .text(""), previewText: "\"\""))
            addTarget(CellTransformTarget(id: "gen.zero", category: "Number", title: "Zero (0)", targetValue: .integer(0)))
            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: .nullValue,
                detectedKinds: [.nullValue],
                summary: "NULL value — quick fill & generators available",
                targets: targets
            )

        case .blob(let data):
            detected.append(.blob)
            let hexLower = data.map { String(format: "%02x", $0) }.joined()
            let base64Str = data.base64EncodedString()
            if let utf8 = decodePrintableUTF8(data) {
                addTarget(CellTransformTarget(id: "blob.utf8", category: "Text", title: "UTF-8 Text", targetValue: .text(utf8)))
                summaries.append("UTF-8 text compatible")
            }
            addTarget(CellTransformTarget(id: "blob.hex", category: "Encoding", title: "Hex String", targetValue: .text(hexLower)))
            addTarget(CellTransformTarget(id: "blob.hex0x", category: "Encoding", title: "Hex (0x...)", targetValue: .text("0x" + hexLower)))
            addTarget(CellTransformTarget(id: "blob.base64", category: "Encoding", title: "Base64", targetValue: .text(base64Str)))
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            addTarget(CellTransformTarget(id: "blob.sha256", category: "Hash", title: "SHA-256", targetValue: .text(sha)))
            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: .blob,
                detectedKinds: detected,
                summary: summaries.isEmpty ? "\(data.count) bytes binary" : "\(data.count) bytes (\(summaries[0]))",
                targets: targets
            )

        case .boolean(let flag):
            detected.append(.booleanValue)
            addTarget(CellTransformTarget(id: "bool.toggle", category: "Boolean", title: "Toggle Boolean", targetValue: .boolean(!flag)))
            addTarget(CellTransformTarget(id: "bool.int", category: "Number", title: "Integer (1 / 0)", targetValue: .integer(flag ? 1 : 0)))
            addTarget(CellTransformTarget(id: "bool.upper", category: "Text", title: "TRUE / FALSE", targetValue: .text(flag ? "TRUE" : "FALSE")))
            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: .booleanValue,
                detectedKinds: detected,
                summary: flag ? "true (1)" : "false (0)",
                targets: targets
            )

        case .integer(let intVal):
            if let (tsKind, date) = detectTimestamp(from: intVal) {
                detected.append(tsKind)
                summaries.append(formatLocalDateTime(date))
                appendTimestampTargets(for: date, sourceKind: tsKind, rawInt: intVal, addTarget: addTarget)
            }
            detected.append(.integer)
            appendIntegerTargets(for: intVal, addTarget: addTarget)
            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: detected.first ?? .integer,
                detectedKinds: detected,
                summary: summaries.first ?? formatGroupedInteger(intVal),
                targets: targets
            )

        case .real(let doubleVal):
            detected.append(.decimal)
            appendDecimalTargets(for: doubleVal, addTarget: addTarget)
            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: .decimal,
                detectedKinds: detected,
                summary: String(doubleVal),
                targets: targets
            )

        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

            // 1. JSON Object / Array
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
               let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                let kind: DetectedCellSourceKind = trimmed.hasPrefix("[") ? .jsonArray : .jsonObject
                detected.append(kind)
                if let dict = obj as? [String: Any] {
                    summaries.append("JSON object with \(dict.count) key(s)")
                } else if let arr = obj as? [Any] {
                    summaries.append("JSON array with \(arr.count) item(s)")
                }
                appendJSONTargets(jsonObject: obj, rawText: trimmed, prefix: "json", addTarget: addTarget)
            }

            // 2. Escaped JSON string (e.g. "{\"a\":1}" or {\"a\":1})
            if !detected.contains(.jsonObject), !detected.contains(.jsonArray),
               let (unescapedRaw, parsedObj) = detectEscapedJSON(trimmed) {
                detected.append(.escapedJSON)
                summaries.append("Escaped JSON payload")
                addTarget(CellTransformTarget(id: "ejson.raw", category: "JSON", title: "Unescape JSON", targetValue: .text(unescapedRaw)))
                appendJSONTargets(jsonObject: parsedObj, rawText: unescapedRaw, prefix: "ejson", addTarget: addTarget)
            }

            // 3. JWT Token
            if let jwtInfo = detectJWT(trimmed) {
                detected.append(.jwt)
                summaries.append(jwtInfo.summary)
                addTarget(CellTransformTarget(id: "jwt.payload", category: "JWT", title: "JWT Payload (Pretty JSON)", targetValue: .text(jwtInfo.prettyPayload)))
                addTarget(CellTransformTarget(id: "jwt.full", category: "JWT", title: "JWT Header + Payload", targetValue: .text(jwtInfo.prettyCombined)))
            }

            // 4. UUID
            if let uuidInfo = detectUUID(trimmed) {
                detected.append(.uuid)
                summaries.append(uuidInfo.hasHyphens ? "Standard UUID" : "Compact 32-char UUID")
                if trimmed != uuidInfo.lowercaseDashed {
                    addTarget(CellTransformTarget(id: "uuid.lower", category: "UUID", title: "UUID (lowercase)", targetValue: .text(uuidInfo.lowercaseDashed)))
                }
                if trimmed != uuidInfo.uppercaseDashed {
                    addTarget(CellTransformTarget(id: "uuid.upper", category: "UUID", title: "UUID (UPPERCASE)", targetValue: .text(uuidInfo.uppercaseDashed)))
                }
                if trimmed != uuidInfo.compactLower {
                    addTarget(CellTransformTarget(id: "uuid.compact", category: "UUID", title: "UUID Compact (No Hyphens)", targetValue: .text(uuidInfo.compactLower)))
                }
                addTarget(CellTransformTarget(id: "uuid.b64", category: "Encoding", title: "UUID Bytes (Base64)", targetValue: .text(uuidInfo.bytes.base64EncodedString())))
            }

            // 5. URL & Percent-encoded strings
            if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"), url.host != nil {
                detected.append(.url)
                summaries.append("URL host: \(url.host ?? "")")
                if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let queryItems = comps.queryItems, !queryItems.isEmpty {
                    var dict: [String: String] = [:]
                    for q in queryItems { dict[q.name] = q.value ?? "" }
                    if let pretty = prettyJSONString(from: dict) {
                        addTarget(CellTransformTarget(id: "url.params", category: "JSON", title: "Query Params → JSON", targetValue: .text(pretty)))
                    }
                }
            }
            if let decodedURL = trimmed.removingPercentEncoding, decodedURL != trimmed, trimmed.contains("%") {
                if !detected.contains(.url) { detected.append(.urlEncoded) }
                addTarget(CellTransformTarget(id: "url.decode", category: "Encoding", title: "URL Decode", targetValue: .text(decodedURL)))
            }

            // 6. Date / DateTime strings (ISO 8601 or SQL datetime)
            if let (dtKind, parsedDate) = detectDateString(trimmed) {
                detected.append(dtKind)
                summaries.append("Unix: \(Int64(parsedDate.timeIntervalSince1970))")
                appendDateStringTargets(for: parsedDate, original: trimmed, addTarget: addTarget)
            }

            // 7. Numeric / Timestamp / Boolean strings
            if let intVal = Int64(trimmed) {
                let preserveText = columnIsTextLike(columnHintType)
                if let (tsKind, date) = detectTimestamp(from: intVal) {
                    detected.append(tsKind)
                    summaries.append(formatLocalDateTime(date))
                    appendTimestampTargets(for: date, sourceKind: tsKind, rawInt: intVal, addTarget: addTarget, preferTextNumbers: preserveText)
                }
                detected.append(.integer)
                appendIntegerTargets(for: intVal, addTarget: addTarget, includeIntValue: !preserveText)
            } else if let doubleVal = Double(trimmed), trimmed.contains(".") || trimmed.contains("e") || trimmed.contains("E") {
                detected.append(.decimal)
                appendDecimalTargets(for: doubleVal, addTarget: addTarget)
            } else if ["true", "false"].contains(trimmed.lowercased()) {
                let flag = trimmed.lowercased() == "true"
                detected.append(.booleanValue)
                addTarget(CellTransformTarget(id: "bool.toggle", category: "Boolean", title: "Toggle Boolean", targetValue: .text(flag ? "false" : "true")))
                addTarget(CellTransformTarget(id: "bool.int", category: "Number", title: "Integer (1 / 0)", targetValue: .integer(flag ? 1 : 0)))
            }

            // 8. Hex string (requiring 0x prefix or at least one hex letter a-f to avoid colliding with pure decimal IDs)
            if !detected.contains(.uuid), let hexInfo = detectHexString(trimmed) {
                detected.append(.hex)
                if let utf8 = decodePrintableUTF8(hexInfo.bytes) {
                    summaries.append("Hex → UTF-8: \(utf8.prefix(40))")
                    addTarget(CellTransformTarget(id: "hex.utf8", category: "Text", title: "Hex → UTF-8 Text", targetValue: .text(utf8)))
                }
                addTarget(CellTransformTarget(id: "hex.b64", category: "Encoding", title: "Hex → Base64", targetValue: .text(hexInfo.bytes.base64EncodedString())))
                if hexInfo.bytes.count <= 8 && !hexInfo.bytes.isEmpty {
                    let uintVal = hexInfo.bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                    addTarget(CellTransformTarget(id: "hex.dec", category: "Number", title: "Hex → Decimal", targetValue: .text(String(uintVal))))
                }
                let bareLower = hexInfo.bareLower
                let bareUpper = bareLower.uppercased()
                if trimmed != "0x" + bareLower {
                    addTarget(CellTransformTarget(id: "hex.0x", category: "Hex", title: "Add 0x Prefix", targetValue: .text("0x" + bareLower)))
                }
                if trimmed != bareLower {
                    addTarget(CellTransformTarget(id: "hex.bare_lower", category: "Hex", title: "Bare Lowercase Hex", targetValue: .text(bareLower)))
                }
                if trimmed != bareUpper {
                    addTarget(CellTransformTarget(id: "hex.bare_upper", category: "Hex", title: "Bare Uppercase Hex", targetValue: .text(bareUpper)))
                }
            }

            // 9. Base64 string
            if !detected.contains(.jwt), !detected.contains(.integer), !detected.contains(.hex), !detected.contains(.uuid),
               let decodedB64 = detectBase64(trimmed) {
                detected.append(.base64)
                if let utf8 = decodePrintableUTF8(decodedB64) {
                    summaries.append("Base64 → UTF-8 (\(decodedB64.count) B)")
                    addTarget(CellTransformTarget(id: "b64.utf8", category: "Text", title: "Base64 Decode → UTF-8", targetValue: .text(utf8)))
                    let t = utf8.trimmingCharacters(in: .whitespacesAndNewlines)
                    if (t.hasPrefix("{") || t.hasPrefix("[")),
                       let jsonObj = try? JSONSerialization.jsonObject(with: Data(t.utf8)),
                       let pretty = prettyJSONString(from: jsonObj) {
                        addTarget(CellTransformTarget(id: "b64.json", category: "JSON", title: "Base64 → Pretty JSON", targetValue: .text(pretty)))
                    }
                } else {
                    summaries.append("Base64 binary (\(decodedB64.count) B)")
                }
                let hexStr = decodedB64.map { String(format: "%02x", $0) }.joined()
                addTarget(CellTransformTarget(id: "b64.hex", category: "Encoding", title: "Base64 Decode → Hex", targetValue: .text(hexStr)))
            }

            if detected.isEmpty {
                detected.append(.plainText)
            }

            // General text transforms (always handy, non-redundant)
            appendGeneralTextTargets(for: raw, trimmed: trimmed, addTarget: addTarget)

            return CellTransformAnalysis(
                sourceValue: value,
                primaryKind: detected[0],
                detectedKinds: detected,
                summary: summaries.first ?? "\(raw.count) chars",
                targets: targets
            )
        }
    }

    // MARK: - Timestamp Helpers

    private static func detectTimestamp(from intVal: Int64) -> (DetectedCellSourceKind, Date)? {
        if (1_000_000_000...9_999_999_999).contains(intVal) {
            return (.unixSeconds, Date(timeIntervalSince1970: TimeInterval(intVal)))
        }
        if (1_000_000_000_000...9_999_999_999_999).contains(intVal) {
            return (.unixMilliseconds, Date(timeIntervalSince1970: TimeInterval(intVal) / 1_000.0))
        }
        if (1_000_000_000_000_000...9_999_999_999_999_999).contains(intVal) {
            return (.unixMicroseconds, Date(timeIntervalSince1970: TimeInterval(intVal) / 1_000_000.0))
        }
        if intVal >= 1_000_000_000_000_000_000 {
            return (.unixNanoseconds, Date(timeIntervalSince1970: TimeInterval(intVal) / 1_000_000_000.0))
        }
        return nil
    }

    private static func appendTimestampTargets(
        for date: Date,
        sourceKind: DetectedCellSourceKind,
        rawInt: Int64,
        addTarget: (CellTransformTarget) -> Void,
        preferTextNumbers: Bool = false
    ) {
        addTarget(CellTransformTarget(id: "ts.local", category: "Time", title: "Local DateTime", targetValue: .text(formatLocalDateTime(date))))
        addTarget(CellTransformTarget(id: "ts.iso_utc", category: "Time", title: "ISO 8601 (UTC)", targetValue: .text(formatISO8601(date, utc: true))))
        addTarget(CellTransformTarget(id: "ts.iso_local", category: "Time", title: "ISO 8601 (Local)", targetValue: .text(formatISO8601(date, utc: false))))
        addTarget(CellTransformTarget(id: "ts.date_only", category: "Time", title: "Date Only (YYYY-MM-DD)", targetValue: .text(formatLocalDateOnly(date))))
        addTarget(CellTransformTarget(id: "ts.relative", category: "Time", title: "Relative Time", targetValue: .text(formatRelativeTime(date))))

        let secs = Int64(date.timeIntervalSince1970)
        let millis = Int64(date.timeIntervalSince1970 * 1_000.0)
        if sourceKind != .unixSeconds && secs != rawInt {
            let val: CellValue = preferTextNumbers ? .text(String(secs)) : .integer(secs)
            addTarget(CellTransformTarget(id: "ts.sec", category: "Time", title: "Unix Timestamp (s)", targetValue: val))
        }
        if sourceKind != .unixMilliseconds && millis != rawInt {
            let val: CellValue = preferTextNumbers ? .text(String(millis)) : .integer(millis)
            addTarget(CellTransformTarget(id: "ts.ms", category: "Time", title: "Unix Timestamp (ms)", targetValue: val))
        }
    }

    // MARK: - Date String Helpers

    private static func detectDateString(_ input: String) -> (DetectedCellSourceKind, Date)? {
        guard input.count >= 10, input.count <= 40 else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: input) {
            return (.iso8601, d)
        }

        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        if let d = isoBasic.date(from: input) {
            return (.iso8601, d)
        }

        let formats = [
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd"
        ]
        for fmt in formats {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = .current
            df.dateFormat = fmt
            if let d = df.date(from: input) {
                return (.sqlDateTime, d)
            }
        }
        return nil
    }

    private static func appendDateStringTargets(
        for date: Date,
        original: String,
        addTarget: (CellTransformTarget) -> Void
    ) {
        let secs = Int64(date.timeIntervalSince1970)
        let millis = Int64(date.timeIntervalSince1970 * 1_000.0)
        addTarget(CellTransformTarget(id: "dt.unix_s", category: "Time", title: "Unix Timestamp (s)", targetValue: .integer(secs)))
        addTarget(CellTransformTarget(id: "dt.unix_ms", category: "Time", title: "Unix Timestamp (ms)", targetValue: .integer(millis)))

        let isoUTC = formatISO8601(date, utc: true)
        if isoUTC != original {
            addTarget(CellTransformTarget(id: "dt.iso_utc", category: "Time", title: "ISO 8601 (UTC)", targetValue: .text(isoUTC)))
        }
        let localDT = formatLocalDateTime(date)
        if localDT != original {
            addTarget(CellTransformTarget(id: "dt.local", category: "Time", title: "Local DateTime", targetValue: .text(localDT)))
        }
        let dateOnly = formatLocalDateOnly(date)
        if dateOnly != original {
            addTarget(CellTransformTarget(id: "dt.date", category: "Time", title: "Date Only", targetValue: .text(dateOnly)))
        }
        addTarget(CellTransformTarget(id: "dt.relative", category: "Time", title: "Relative Time", targetValue: .text(formatRelativeTime(date))))
    }

    // MARK: - JSON & JWT Helpers

    private static func appendJSONTargets(
        jsonObject: Any,
        rawText: String,
        prefix: String,
        addTarget: (CellTransformTarget) -> Void
    ) {
        if let pretty = prettyJSONString(from: jsonObject), pretty != rawText {
            addTarget(CellTransformTarget(id: "\(prefix).pretty", category: "JSON", title: "Pretty JSON", targetValue: .text(pretty)))
        }
        if let minifiedData = try? JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys]),
           let minified = String(data: minifiedData, encoding: .utf8),
           minified != rawText {
            addTarget(CellTransformTarget(id: "\(prefix).minify", category: "JSON", title: "Minified JSON", targetValue: .text(minified)))
        }
        let targetForEscape = (try? JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? rawText
        if let encodedArray = try? JSONEncoder().encode([targetForEscape]),
           let encodedArrayStr = String(data: encodedArray, encoding: .utf8),
           encodedArrayStr.count >= 2 {
            let quoted = String(encodedArrayStr.dropFirst().dropLast())
            addTarget(CellTransformTarget(id: "\(prefix).escape", category: "JSON", title: "Escaped JSON String", targetValue: .text(quoted)))
        }
    }

    private static func detectEscapedJSON(_ input: String) -> (String, Any)? {
        var candidate: String?
        if input.hasPrefix("\"") && input.hasSuffix("\""),
           let data = input.data(using: .utf8),
           let unquoted = try? JSONDecoder().decode(String.self, from: data) {
            candidate = unquoted
        } else if input.contains("\\\"") {
            let wrapped = "\"\(input)\""
            if let data = wrapped.data(using: .utf8),
               let unquoted = try? JSONDecoder().decode(String.self, from: data) {
                candidate = unquoted
            }
        }
        guard let unescaped = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              (unescaped.hasPrefix("{") && unescaped.hasSuffix("}")) || (unescaped.hasPrefix("[") && unescaped.hasSuffix("]")),
              let obj = try? JSONSerialization.jsonObject(with: Data(unescaped.utf8)) else {
            return nil
        }
        return (unescaped, obj)
    }

    private struct JWTDecodeResult {
        let summary: String
        let prettyPayload: String
        let prettyCombined: String
    }

    private static func detectJWT(_ input: String) -> JWTDecodeResult? {
        let parts = input.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = decodeBase64URL(String(parts[0])),
              let payloadData = decodeBase64URL(String(parts[1])),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData),
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData),
              let prettyPayload = prettyJSONString(from: payloadObj) else {
            return nil
        }
        let alg = (headerObj as? [String: Any])?["alg"] as? String ?? "JWT"
        let combined: [String: Any] = ["header": headerObj, "payload": payloadObj]
        let prettyCombined = prettyJSONString(from: combined) ?? prettyPayload
        return JWTDecodeResult(
            summary: "JWT (\(alg))",
            prettyPayload: prettyPayload,
            prettyCombined: prettyCombined
        )
    }

    // MARK: - UUID / Hex / Base64 Helpers

    private struct UUIDMatch {
        let hasHyphens: Bool
        let lowercaseDashed: String
        let uppercaseDashed: String
        let compactLower: String
        let bytes: Data
    }

    private static func detectUUID(_ input: String) -> UUIDMatch? {
        if input.count == 36, let parsed = UUID(uuidString: input) {
            let tuple = parsed.uuid
            let data = Data([
                tuple.0, tuple.1, tuple.2, tuple.3, tuple.4, tuple.5, tuple.6, tuple.7,
                tuple.8, tuple.9, tuple.10, tuple.11, tuple.12, tuple.13, tuple.14, tuple.15
            ])
            let lower = parsed.uuidString.lowercased()
            return UUIDMatch(
                hasHyphens: true,
                lowercaseDashed: lower,
                uppercaseDashed: parsed.uuidString.uppercased(),
                compactLower: lower.replacingOccurrences(of: "-", with: ""),
                bytes: data
            )
        }
        if input.count == 32 && input.allSatisfy({ $0.isHexDigit }) && input.contains(where: { $0.isLetter }) {
            let chars = Array(input)
            let formatted = [
                String(chars[0..<8]),
                String(chars[8..<12]),
                String(chars[12..<16]),
                String(chars[16..<20]),
                String(chars[20..<32])
            ].joined(separator: "-")
            if let parsed = UUID(uuidString: formatted) {
                let tuple = parsed.uuid
                let data = Data([
                    tuple.0, tuple.1, tuple.2, tuple.3, tuple.4, tuple.5, tuple.6, tuple.7,
                    tuple.8, tuple.9, tuple.10, tuple.11, tuple.12, tuple.13, tuple.14, tuple.15
                ])
                let lower = parsed.uuidString.lowercased()
                return UUIDMatch(
                    hasHyphens: false,
                    lowercaseDashed: lower,
                    uppercaseDashed: parsed.uuidString.uppercased(),
                    compactLower: lower.replacingOccurrences(of: "-", with: ""),
                    bytes: data
                )
            }
        }
        return nil
    }

    private static func detectHexString(_ input: String) -> (bareLower: String, bytes: Data)? {
        let hasPrefix = input.hasPrefix("0x") || input.hasPrefix("0X")
        let bare = hasPrefix ? String(input.dropFirst(2)) : input
        guard bare.count >= 4, bare.count % 2 == 0, bare.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        if !hasPrefix && !bare.contains(where: { $0.isLetter }) {
            return nil
        }
        var bytes = Data(capacity: bare.count / 2)
        var idx = bare.startIndex
        while idx < bare.endIndex {
            let nextIdx = bare.index(idx, offsetBy: 2)
            guard let byte = UInt8(bare[idx..<nextIdx], radix: 16) else { return nil }
            bytes.append(byte)
            idx = nextIdx
        }
        return (bare.lowercased(), bytes)
    }

    private static func detectBase64(_ input: String) -> Data? {
        guard input.count >= 8, !input.contains(" ") else { return nil }
        if let standard = Data(base64Encoded: input),
           standard.base64EncodedString() == input,
           (input.contains("=") || input.contains("+") || input.contains("/") || decodePrintableUTF8(standard) != nil) {
            return standard
        }
        if (input.contains("-") || input.contains("_")), let urlSafe = decodeBase64URL(input) {
            return urlSafe
        }
        return nil
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var str = input.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = str.count % 4
        if rem > 0 {
            str.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: str)
    }

    // MARK: - Numeric & General Text Helpers

    private static func appendIntegerTargets(
        for value: Int64,
        addTarget: (CellTransformTarget) -> Void,
        includeIntValue: Bool = false
    ) {
        if includeIntValue {
            addTarget(CellTransformTarget(id: "num.int", category: "Number", title: "As Integer", targetValue: .integer(value)))
        }
        if value >= 0 {
            addTarget(CellTransformTarget(id: "num.hex", category: "Number", title: "Hexadecimal (0x...)", targetValue: .text("0x" + String(value, radix: 16))))
            addTarget(CellTransformTarget(id: "num.bin", category: "Number", title: "Binary (0b...)", targetValue: .text("0b" + String(value, radix: 2))))
            addTarget(CellTransformTarget(id: "num.filesize", category: "Number", title: "Human File Size", targetValue: .text(ByteCountFormatter.string(fromByteCount: value, countStyle: .file))))
        } else {
            addTarget(CellTransformTarget(id: "num.hex", category: "Number", title: "Hexadecimal", targetValue: .text(String(value, radix: 16))))
        }
        let grouped = formatGroupedInteger(value)
        if grouped != String(value) {
            addTarget(CellTransformTarget(id: "num.grouped", category: "Number", title: "Formatted Number", targetValue: .text(grouped)))
        }
        if value == 0 || value == 1 {
            addTarget(CellTransformTarget(id: "num.bool", category: "Boolean", title: "Boolean (true / false)", targetValue: .boolean(value == 1)))
        }
    }

    private static func appendDecimalTargets(
        for value: Double,
        addTarget: (CellTransformTarget) -> Void
    ) {
        let pct = String(format: "%.2f%%", value * 100.0)
        addTarget(CellTransformTarget(id: "dec.pct", category: "Number", title: "Percentage (×100%)", targetValue: .text(pct)))
        let rounded2 = (value * 100.0).rounded() / 100.0
        if rounded2 != value {
            addTarget(CellTransformTarget(id: "dec.round2", category: "Number", title: "Round (2 decimals)", targetValue: .real(rounded2)))
        }
        addTarget(CellTransformTarget(id: "dec.trunc", category: "Number", title: "Truncate to Integer", targetValue: .integer(Int64(value))))
        addTarget(CellTransformTarget(id: "dec.sci", category: "Number", title: "Scientific Notation", targetValue: .text(String(format: "%.4e", value))))
    }

    private static func appendGeneralTextTargets(
        for raw: String,
        trimmed: String,
        addTarget: (CellTransformTarget) -> Void
    ) {
        if trimmed != raw {
            addTarget(CellTransformTarget(id: "txt.trim", category: "Text", title: "Trim Whitespace", targetValue: .text(trimmed)))
        }
        let upper = raw.uppercased()
        if upper != raw {
            addTarget(CellTransformTarget(id: "txt.upper", category: "Text", title: "UPPERCASE", targetValue: .text(upper)))
        }
        let lower = raw.lowercased()
        if lower != raw {
            addTarget(CellTransformTarget(id: "txt.lower", category: "Text", title: "lowercase", targetValue: .text(lower)))
        }
        let data = Data(raw.utf8)
        addTarget(CellTransformTarget(id: "txt.b64", category: "Encoding", title: "Base64 Encode", targetValue: .text(data.base64EncodedString())))
        if let urlEncoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), urlEncoded != raw {
            addTarget(CellTransformTarget(id: "txt.urlenc", category: "Encoding", title: "URL Encode", targetValue: .text(urlEncoded)))
        }
        let hexEncoded = data.map { String(format: "%02x", $0) }.joined()
        addTarget(CellTransformTarget(id: "txt.hex", category: "Encoding", title: "Hex Encode (UTF-8)", targetValue: .text(hexEncoded)))
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        addTarget(CellTransformTarget(id: "txt.sha256", category: "Hash", title: "SHA-256", targetValue: .text(sha256)))
    }

    // MARK: - Utilities

    private static func columnIsTextLike(_ hintType: String?) -> Bool {
        let upper = (hintType ?? "").uppercased()
        return upper.contains("CHAR") || upper.contains("TEXT") || upper.contains("STRING")
    }

    private static func decodePrintableUTF8(_ data: Data) -> String? {
        guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return nil }
        for scalar in str.unicodeScalars {
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" {
                return nil
            }
            if scalar.value == 0xFFFD {
                return nil
            }
        }
        return str
    }

    private static func prettyJSONString(from object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private static func formatISO8601(_ date: Date, utc: Bool) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = utc ? TimeZone(secondsFromGMT: 0) : .current
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    private static func formatLocalDateTime(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: date)
    }

    private static func formatLocalDateOnly(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    private static func formatRelativeTime(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }

    private static func formatGroupedInteger(_ value: Int64) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}
