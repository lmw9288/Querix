import Foundation
import TableForgeCore

public typealias BSONDocument = [(key: String, value: BSONValue)]

public enum BSONValue: Sendable {
    case double(Double)
    case string(String)
    case document(BSONDocument)
    case array([BSONValue])
    case binary(subtype: UInt8, data: Data)
    case objectId(Data)
    case bool(Bool)
    case utcDate(Int64)
    case null
    case int32(Int32)
    case timestamp(UInt64)
    case int64(Int64)

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .objectId(let d): return d.map { String(format: "%02x", $0) }.joined()
        case .int32(let i): return String(i)
        case .int64(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .int32(let v): return Int64(v)
        case .int64(let v): return v
        case .double(let d): return Int64(d)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        if case .int32(let i) = self { return i != 0 }
        if case .int64(let i) = self { return i != 0 }
        if case .double(let d) = self { return d != 0 }
        return nil
    }

    public var documentValue: BSONDocument? {
        if case .document(let doc) = self { return doc }
        return nil
    }

    public var arrayValue: [BSONValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    public func toJSONObject() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int32(let i): return i
        case .int64(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .objectId(let d): return d.map { String(format: "%02x", $0) }.joined()
        case .utcDate(let ms):
            let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
            return ISO8601DateFormatter().string(from: date)
        case .timestamp(let ts):
            return String(ts)
        case .binary(_, let d):
            return d.base64EncodedString()
        case .array(let items):
            return items.map { $0.toJSONObject() }
        case .document(let pairs):
            var dict: [String: Any] = [:]
            for (k, v) in pairs {
                dict[k] = v.toJSONObject()
            }
            return dict
        }
    }

    public func toCellValue() -> CellValue {
        switch self {
        case .null: return .null
        case .bool(let b): return .boolean(b)
        case .int32(let i): return .integer(Int64(i))
        case .int64(let i): return .integer(i)
        case .double(let d): return .real(d)
        case .string(let s): return .text(s)
        case .objectId(let d): return .text(d.map { String(format: "%02x", $0) }.joined())
        case .utcDate(let ms):
            let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
            return .text(ISO8601DateFormatter().string(from: date))
        case .timestamp(let ts):
            return .integer(Int64(bitPattern: ts))
        case .binary(_, let d):
            return .blob(d)
        case .document, .array:
            let obj = toJSONObject()
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let s = String(data: data, encoding: .utf8) {
                return .text(s)
            }
            return .text("{}")
        }
    }
}

public extension Array where Element == (key: String, value: BSONValue) {
    subscript(key: String) -> BSONValue? {
        first(where: { $0.key == key })?.value
    }
}

public enum BSONCodec {
    public static func encodeDocument(_ doc: BSONDocument) -> Data {
        var body = Data()
        for (key, val) in doc {
            encodeElement(key: key, value: val, into: &body)
        }
        body.append(0x00)
        var full = Data()
        appendInt32(Int32(body.count + 4), to: &full)
        full.append(body)
        return full
    }

    public static func encodeFromJSON(_ any: Any) -> BSONValue {
        if any is NSNull { return .null }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let d = num.doubleValue
            if floor(d) == d && d >= Double(Int32.min) && d <= Double(Int32.max) {
                return .int32(num.int32Value)
            }
            if floor(d) == d && d >= Double(Int64.min) && d <= Double(Int64.max) {
                return .int64(num.int64Value)
            }
            return .double(d)
        }
        if let s = any as? String { return .string(s) }
        if let arr = any as? [Any] {
            return .array(arr.map { encodeFromJSON($0) })
        }
        if let dict = any as? [String: Any] {
            let pairs: BSONDocument = dict.keys.sorted().compactMap { key in
                guard let val = dict[key] else { return nil }
                return (key, encodeFromJSON(val))
            }
            return .document(pairs)
        }
        return .string(String(describing: any))
    }

    public static func decodeDocument(from data: Data, at startOffset: Int = 0) -> (doc: BSONDocument, nextOffset: Int)? {
        guard startOffset + 4 <= data.count else { return nil }
        let docLen = Int(readInt32(data, offset: startOffset))
        guard docLen >= 5, startOffset + docLen <= data.count else { return nil }
        let docEnd = startOffset + docLen
        var cursor = startOffset + 4
        var result: BSONDocument = []

        while cursor < docEnd - 1 {
            let typeByte = data[cursor]
            cursor += 1
            if typeByte == 0 { break }
            guard let (key, afterKey) = readCString(data, offset: cursor) else { return nil }
            cursor = afterKey

            switch typeByte {
            case 0x01: // Double
                guard cursor + 8 <= docEnd else { return nil }
                let bits = readUInt64(data, offset: cursor)
                result.append((key, .double(Double(bitPattern: bits))))
                cursor += 8
            case 0x02: // UTF-8 String
                guard cursor + 4 <= docEnd else { return nil }
                let len = Int(readInt32(data, offset: cursor))
                cursor += 4
                guard len >= 1, cursor + len <= docEnd else { return nil }
                let str = String(data: data[cursor..<(cursor + len - 1)], encoding: .utf8) ?? ""
                result.append((key, .string(str)))
                cursor += len
            case 0x03: // Embedded Document
                guard let sub = decodeDocument(from: data, at: cursor) else { return nil }
                result.append((key, .document(sub.doc)))
                cursor = sub.nextOffset
            case 0x04: // Array
                guard let sub = decodeDocument(from: data, at: cursor) else { return nil }
                result.append((key, .array(sub.doc.map(\.value))))
                cursor = sub.nextOffset
            case 0x05: // Binary
                guard cursor + 5 <= docEnd else { return nil }
                let len = Int(readInt32(data, offset: cursor))
                let subtype = data[cursor + 4]
                cursor += 5
                guard len >= 0, cursor + len <= docEnd else { return nil }
                result.append((key, .binary(subtype: subtype, data: Data(data[cursor..<(cursor + len)]))))
                cursor += len
            case 0x06, 0x0A: // Undefined / Null
                result.append((key, .null))
            case 0x07: // ObjectId
                guard cursor + 12 <= docEnd else { return nil }
                result.append((key, .objectId(Data(data[cursor..<(cursor + 12)]))))
                cursor += 12
            case 0x08: // Bool
                guard cursor + 1 <= docEnd else { return nil }
                result.append((key, .bool(data[cursor] != 0)))
                cursor += 1
            case 0x09: // UTC Datetime
                guard cursor + 8 <= docEnd else { return nil }
                let ms = Int64(bitPattern: readUInt64(data, offset: cursor))
                result.append((key, .utcDate(ms)))
                cursor += 8
            case 0x10: // Int32
                guard cursor + 4 <= docEnd else { return nil }
                result.append((key, .int32(readInt32(data, offset: cursor))))
                cursor += 4
            case 0x11: // Timestamp
                guard cursor + 8 <= docEnd else { return nil }
                result.append((key, .timestamp(readUInt64(data, offset: cursor))))
                cursor += 8
            case 0x12: // Int64
                guard cursor + 8 <= docEnd else { return nil }
                result.append((key, .int64(Int64(bitPattern: readUInt64(data, offset: cursor)))))
                cursor += 8
            case 0x13: // Decimal128 (read 16 bytes -> fallback string/blob representation)
                guard cursor + 16 <= docEnd else { return nil }
                result.append((key, .string("<Decimal128>")))
                cursor += 16
            case 0xFF, 0x7F: // MinKey / MaxKey
                result.append((key, .null))
            default:
                return nil
            }
        }
        return (result, docEnd)
    }

    private static func encodeElement(key: String, value: BSONValue, into data: inout Data) {
        switch value {
        case .double(let d):
            data.append(0x01)
            appendCString(key, to: &data)
            appendUInt64(d.bitPattern, to: &data)
        case .string(let s):
            data.append(0x02)
            appendCString(key, to: &data)
            let utf8 = Data(s.utf8)
            appendInt32(Int32(utf8.count + 1), to: &data)
            data.append(utf8)
            data.append(0x00)
        case .document(let doc):
            data.append(0x03)
            appendCString(key, to: &data)
            data.append(encodeDocument(doc))
        case .array(let arr):
            data.append(0x04)
            appendCString(key, to: &data)
            let doc = arr.enumerated().map { (String($0.offset), $0.element) }
            data.append(encodeDocument(doc))
        case .binary(let subtype, let bin):
            data.append(0x05)
            appendCString(key, to: &data)
            appendInt32(Int32(bin.count), to: &data)
            data.append(subtype)
            data.append(bin)
        case .objectId(let oid):
            data.append(0x07)
            appendCString(key, to: &data)
            data.append(oid.prefix(12))
        case .bool(let b):
            data.append(0x08)
            appendCString(key, to: &data)
            data.append(b ? 0x01 : 0x00)
        case .utcDate(let ms):
            data.append(0x09)
            appendCString(key, to: &data)
            appendUInt64(UInt64(bitPattern: ms), to: &data)
        case .null:
            data.append(0x0A)
            appendCString(key, to: &data)
        case .int32(let i):
            data.append(0x10)
            appendCString(key, to: &data)
            appendInt32(i, to: &data)
        case .timestamp(let ts):
            data.append(0x11)
            appendCString(key, to: &data)
            appendUInt64(ts, to: &data)
        case .int64(let i):
            data.append(0x12)
            appendCString(key, to: &data)
            appendUInt64(UInt64(bitPattern: i), to: &data)
        }
    }

    private static func appendCString(_ s: String, to data: inout Data) {
        data.append(contentsOf: s.utf8)
        data.append(0x00)
    }

    private static func appendInt32(_ val: Int32, to data: inout Data) {
        var le = val.littleEndian
        data.append(Data(bytes: &le, count: 4))
    }

    private static func appendUInt64(_ val: UInt64, to data: inout Data) {
        var le = val.littleEndian
        data.append(Data(bytes: &le, count: 8))
    }

    static func readInt32(_ data: Data, offset: Int) -> Int32 {
        Int32(data[offset])
            | (Int32(data[offset + 1]) << 8)
            | (Int32(data[offset + 2]) << 16)
            | (Int32(data[offset + 3]) << 24)
    }

    static func readUInt64(_ data: Data, offset: Int) -> UInt64 {
        var val: UInt64 = 0
        for shift in 0..<8 {
            val |= UInt64(data[offset + shift]) << (shift * 8)
        }
        return val
    }

    private static func readCString(_ data: Data, offset: Int) -> (String, Int)? {
        var idx = offset
        while idx < data.count {
            if data[idx] == 0 {
                let s = String(data: data[offset..<idx], encoding: .utf8) ?? ""
                return (s, idx + 1)
            }
            idx += 1
        }
        return nil
    }
}
