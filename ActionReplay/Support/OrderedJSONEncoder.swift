import Foundation

/// A small JSON encoder that keeps keys in declaration order (Foundation's `JSONEncoder` does not),
/// so exported files read top-down: schema → guide → video → frames.
struct OrderedJSONEncoder {
    func encode<T: Encodable>(_ value: T) throws -> Data {
        let root = JNode()
        try value.encode(to: JEncoder(node: root))
        var out = ""
        root.write(into: &out, indent: 0)
        out += "\n"
        return Data(out.utf8)
    }
}

private final class JNode {
    enum Kind {
        case null, bool(Bool), int(Int), double(Double), string(String), array, object
    }

    var kind: Kind = .null
    var items: [JNode] = []
    var fields: [(String, JNode)] = []

    func write(into out: inout String, indent: Int) {
        let pad = String(repeating: "  ", count: indent + 1)
        let closePad = String(repeating: "  ", count: indent)
        switch kind {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .double(let d):
            if d.isFinite, d == d.rounded(), abs(d) < 1e15 {
                out += String(Int(d))
            } else if d.isFinite {
                out += "\(d)"
            } else {
                out += "null"
            }
        case .string(let s): out += JNode.quote(s)
        case .array:
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += pad
                item.write(into: &out, indent: indent + 1)
                out += i < items.count - 1 ? ",\n" : "\n"
            }
            out += closePad + "]"
        case .object:
            if fields.isEmpty { out += "{}"; return }
            out += "{\n"
            for (i, (key, value)) in fields.enumerated() {
                out += pad + JNode.quote(key) + ": "
                value.write(into: &out, indent: indent + 1)
                out += i < fields.count - 1 ? ",\n" : "\n"
            }
            out += closePad + "}"
        }
    }

    static func quote(_ s: String) -> String {
        var r = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": r += "\\\""
            case "\\": r += "\\\\"
            case "\n": r += "\\n"
            case "\r": r += "\\r"
            case "\t": r += "\\t"
            default:
                if scalar.value < 0x20 {
                    r += String(format: "\\u%04x", scalar.value)
                } else {
                    r.unicodeScalars.append(scalar)
                }
            }
        }
        return r + "\""
    }
}

private struct JEncoder: Encoder {
    let node: JNode
    var codingPath: [CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        node.kind = .object
        return KeyedEncodingContainer(JKeyed<Key>(node: node))
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        node.kind = .array
        return JUnkeyed(node: node)
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        JSingle(node: node)
    }

    static func encode<T: Encodable>(_ value: T, into node: JNode) throws {
        switch value {
        case let v as Bool: node.kind = .bool(v)
        case let v as Int: node.kind = .int(v)
        case let v as Double: node.kind = .double(v)
        case let v as Float: node.kind = .double(Double(v))
        case let v as CGFloat: node.kind = .double(Double(v))
        case let v as String: node.kind = .string(v)
        case let v as URL: node.kind = .string(v.absoluteString)
        case let v as UUID: node.kind = .string(v.uuidString)
        default: try value.encode(to: JEncoder(node: node))
        }
    }
}

private struct JKeyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let node: JNode
    var codingPath: [CodingKey] = []

    private func child(_ key: Key) -> JNode {
        let n = JNode()
        node.fields.append((key.stringValue, n))
        return n
    }

    mutating func encodeNil(forKey key: Key) throws { _ = child(key) }
    mutating func encode(_ value: Bool, forKey key: Key) throws { child(key).kind = .bool(value) }
    mutating func encode(_ value: String, forKey key: Key) throws { child(key).kind = .string(value) }
    mutating func encode(_ value: Double, forKey key: Key) throws { child(key).kind = .double(value) }
    mutating func encode(_ value: Float, forKey key: Key) throws { child(key).kind = .double(Double(value)) }
    mutating func encode(_ value: Int, forKey key: Key) throws { child(key).kind = .int(value) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { child(key).kind = .int(Int(value)) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try JEncoder.encode(value, into: child(key)) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
        let c = child(key)
        c.kind = .object
        return KeyedEncodingContainer(JKeyed<NestedKey>(node: c))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        let c = child(key)
        c.kind = .array
        return JUnkeyed(node: c)
    }

    mutating func superEncoder() -> Encoder {
        let n = JNode()
        node.fields.append(("super", n))
        return JEncoder(node: n)
    }

    mutating func superEncoder(forKey key: Key) -> Encoder { JEncoder(node: child(key)) }
}

private struct JUnkeyed: UnkeyedEncodingContainer {
    let node: JNode
    var codingPath: [CodingKey] = []
    var count: Int { node.items.count }

    private func next() -> JNode {
        let n = JNode()
        node.items.append(n)
        return n
    }

    mutating func encodeNil() throws { _ = next() }
    mutating func encode(_ value: Bool) throws { next().kind = .bool(value) }
    mutating func encode(_ value: String) throws { next().kind = .string(value) }
    mutating func encode(_ value: Double) throws { next().kind = .double(value) }
    mutating func encode(_ value: Float) throws { next().kind = .double(Double(value)) }
    mutating func encode(_ value: Int) throws { next().kind = .int(value) }
    mutating func encode<T: Encodable>(_ value: T) throws { try JEncoder.encode(value, into: next()) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        let n = next()
        n.kind = .object
        return KeyedEncodingContainer(JKeyed<NestedKey>(node: n))
    }

    mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        let n = next()
        n.kind = .array
        return JUnkeyed(node: n)
    }

    mutating func superEncoder() -> Encoder { JEncoder(node: next()) }
}

private struct JSingle: SingleValueEncodingContainer {
    let node: JNode
    var codingPath: [CodingKey] = []

    mutating func encodeNil() throws { node.kind = .null }
    mutating func encode(_ value: Bool) throws { node.kind = .bool(value) }
    mutating func encode(_ value: String) throws { node.kind = .string(value) }
    mutating func encode(_ value: Double) throws { node.kind = .double(value) }
    mutating func encode(_ value: Float) throws { node.kind = .double(Double(value)) }
    mutating func encode(_ value: Int) throws { node.kind = .int(value) }
    mutating func encode<T: Encodable>(_ value: T) throws { try JEncoder.encode(value, into: node) }
}
