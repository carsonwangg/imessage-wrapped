// An ordered JSON value and a serialiser that writes exactly what Python's
// json.dumps(obj, ensure_ascii=False, indent=1) writes.
import Foundation

indirect enum J {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case str(String)
    case arr([J])
    case obj([(String, J)])

    static func opt(_ v: Int?) -> J { v.map { .int($0) } ?? .null }
    static func opt(_ v: String?) -> J { v.map { .str($0) } ?? .null }
}

/// {"available": true, **fields} or {"available": false}, like metrics.section().
func section(_ available: Bool, _ fields: [(String, J)] = []) -> J {
    available ? .obj([("available", .bool(true))] + fields) : .obj([("available", .bool(false))])
}

func jsonDumps(_ value: J, indent: Int = 1) -> String {
    var out = ""
    func newline(_ level: Int) {
        out += "\n"
        out += String(repeating: " ", count: indent * level)
    }
    func enc(_ v: J, _ level: Int) {
        switch v {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .double(let d): out += pyFloatRepr(d)
        case .str(let s): encodeString(s, into: &out)
        case .arr(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (i, x) in a.enumerated() {
                if i > 0 { out += "," }
                newline(level + 1)
                enc(x, level + 1)
            }
            newline(level)
            out += "]"
        case .obj(let o):
            if o.isEmpty { out += "{}"; return }
            out += "{"
            for (i, (k, x)) in o.enumerated() {
                if i > 0 { out += "," }
                newline(level + 1)
                encodeString(k, into: &out)
                out += ": "
                enc(x, level + 1)
            }
            newline(level)
            out += "}"
        }
    }
    enc(value, 0)
    return out
}

private let hexDigits = Array("0123456789abcdef")

private func encodeString(_ s: String, into out: inout String) {
    out += "\""
    for c in s.unicodeScalars {
        switch c {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        default:
            if c.value < 0x20 {
                out += "\\u00" + String(hexDigits[Int(c.value >> 4)]) + String(hexDigits[Int(c.value & 0xF)])
            } else {
                out.unicodeScalars.append(c)
            }
        }
    }
    out += "\""
}
