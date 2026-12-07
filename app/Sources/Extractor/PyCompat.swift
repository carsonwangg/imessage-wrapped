// Small helpers that reproduce the exact Python semantics the reference extractor relies on:
// str comparison/equality by code point (not Swift's canonical equivalence), str.strip(),
// str.lower()/upper(), str.isdigit(), the re module's \d \w \s classes, round(), float repr,
// float floor division, and insertion-ordered dicts.
import Foundation

typealias Scalars = [Unicode.Scalar]

/// A string key compared, hashed and ordered by its UTF-8 bytes, which is exactly how Python
/// compares `str` (code point order, no Unicode normalisation).
struct BKey: Hashable, Comparable {
    let bytes: [UInt8]
    init(_ s: String) { bytes = Array(s.utf8) }
    init(_ s: Scalars) { bytes = Array(makeString(s).utf8) }
    var string: String { String(decoding: bytes, as: UTF8.self) }
    static func < (a: BKey, b: BKey) -> Bool { a.bytes.lexicographicallyPrecedes(b.bytes) }
}

@inline(__always) func pyLess(_ a: String, _ b: String) -> Bool {
    a.utf8.lexicographicallyPrecedes(b.utf8)
}

@inline(__always) func pyEq(_ a: String, _ b: String) -> Bool {
    a.utf8.elementsEqual(b.utf8)
}

func makeString<S: Sequence>(_ s: S) -> String where S.Element == Unicode.Scalar {
    var v = String.UnicodeScalarView()
    v.append(contentsOf: s)
    return String(v)
}

extension String {
    var scalars: Scalars { Array(unicodeScalars) }
    /// len(s) in Python: number of code points.
    var pyLen: Int { unicodeScalars.count }
}

// MARK: - character classes

/// Python's str.isspace() / re's \s for str patterns.
func pyIsSpace(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
        return true
    default:
        return false
    }
}

/// re's \d for str patterns (Unicode decimal digits, category Nd).
func pyIsDecimal(_ c: Unicode.Scalar) -> Bool {
    c.properties.numericType == .decimal
}

/// str.isdigit() for one character.
func pyIsDigitChar(_ c: Unicode.Scalar) -> Bool {
    let t = c.properties.numericType
    return t == .decimal || t == .digit
}

/// re's \w for str patterns: str.isalnum() or '_'.
func pyIsWord(_ c: Unicode.Scalar) -> Bool {
    if c == "_" { return true }
    if c.properties.numericType != nil { return true }
    switch c.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
        return true
    default:
        return false
    }
}

@inline(__always) func isAsciiLetter(_ c: Unicode.Scalar) -> Bool {
    (c.value >= 0x41 && c.value <= 0x5A) || (c.value >= 0x61 && c.value <= 0x7A)
}

@inline(__always) func isAsciiLower(_ c: Unicode.Scalar) -> Bool {
    c.value >= 0x61 && c.value <= 0x7A
}

// MARK: - str methods

/// str.strip() with no arguments.
func pyStrip(_ s: Scalars) -> Scalars {
    var lo = 0, hi = s.count
    while lo < hi && pyIsSpace(s[lo]) { lo += 1 }
    while hi > lo && pyIsSpace(s[hi - 1]) { hi -= 1 }
    return Array(s[lo..<hi])
}

func pyStrip(_ s: String) -> String { makeString(pyStrip(s.scalars)) }

/// str.lower(): full case mapping plus the final-sigma rule.
func pyLower(_ s: Scalars) -> Scalars {
    var out = Scalars()
    out.reserveCapacity(s.count)
    for (i, c) in s.enumerated() {
        if c.value < 0x80 {
            out.append((c.value >= 0x41 && c.value <= 0x5A) ? Unicode.Scalar(c.value + 32)! : c)
        } else if c.value == 0x3A3 {
            out.append(Unicode.Scalar(finalSigma(s, i) ? 0x3C2 : 0x3C3)!)
        } else {
            out.append(contentsOf: c.properties.lowercaseMapping.unicodeScalars)
        }
    }
    return out
}

private func finalSigma(_ s: Scalars, _ i: Int) -> Bool {
    var j = i - 1
    while j >= 0 && s[j].properties.isCaseIgnorable { j -= 1 }
    var final = j >= 0 && s[j].properties.isCased
    if final && i + 1 < s.count {
        var k = i + 1
        while k < s.count && s[k].properties.isCaseIgnorable { k += 1 }
        final = k == s.count || !s[k].properties.isCased
    }
    return final
}

func pyLower(_ s: String) -> String { makeString(pyLower(s.scalars)) }

/// str.upper(): full case mapping.
func pyUpper(_ s: Scalars) -> Scalars {
    var out = Scalars()
    for c in s {
        if c.value < 0x80 {
            out.append((c.value >= 0x61 && c.value <= 0x7A) ? Unicode.Scalar(c.value - 32)! : c)
        } else {
            out.append(contentsOf: c.properties.uppercaseMapping.unicodeScalars)
        }
    }
    return out
}

/// re.sub(r"\D", "", s)
func onlyDecimals(_ s: Scalars) -> Scalars { s.filter(pyIsDecimal) }

func contains(_ s: Scalars, _ c: Unicode.Scalar) -> Bool { s.contains(c) }

func hasPrefix(_ s: Scalars, _ p: String) -> Bool {
    let ps = p.scalars
    return s.count >= ps.count && Array(s[0..<ps.count]) == ps
}

// MARK: - numbers

/// A Python number that is either an int or a float (they serialise differently).
enum Num {
    case i(Int)
    case d(Double)
    var double: Double {
        switch self {
        case .i(let v): return Double(v)
        case .d(let v): return v
        }
    }
    var json: J {
        switch self {
        case .i(let v): return .int(v)
        case .d(let v): return .double(v)
        }
    }
}

/// round(x) -> int (round half to even).
func pyRound0(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

/// round(x, n) for n in 1...3: the correctly rounded decimal (half-even on the exact binary
/// value), converted back to the nearest double, exactly as CPython does.
func pyRound(_ x: Double, _ n: Int) -> Double {
    precondition(n >= 1 && n <= 3)
    if !x.isFinite || x == 0 { return x }
    let neg = x < 0
    let a = abs(x)
    let mant: UInt64
    let e2: Int
    if a.isNormal {
        mant = (UInt64(1) << 52) | a.significandBitPattern
        e2 = Int(a.exponent) - 52
    } else {
        mant = a.significandBitPattern
        e2 = -1074
    }
    if e2 >= 0 { return x }                         // already an integer
    var p10: UInt64 = 1
    for _ in 0..<n { p10 *= 10 }
    let (hiPart, loPart) = mant.multipliedFullWidth(by: p10)
    precondition(hiPart == 0)
    let num = loPart
    let s = -e2
    var q: UInt64
    if s >= 64 {
        q = 0                                       // scaled value < 0.5: rounds to 0
    } else {
        q = num >> UInt64(s)
        let r = num & ((UInt64(1) << UInt64(s)) - 1)
        let half = UInt64(1) << UInt64(s - 1)
        if r > half || (r == half && q & 1 == 1) { q += 1 }
    }
    let v = Double(q) / Double(p10)
    return neg ? -v : v
}

/// Python's float // float.
func pyFloorDiv(_ vx: Double, _ wx: Double) -> Double {
    var mod = fmod(vx, wx)
    var div = (vx - mod) / wx
    if mod != 0 {
        if (wx < 0) != (mod < 0) {
            mod += wx
            div -= 1.0
        }
    }
    var floordiv: Double
    if div != 0 {
        floordiv = div.rounded(.down)
        if div - floordiv > 0.5 { floordiv += 1.0 }
    } else {
        floordiv = (vx / wx).sign == .minus ? -0.0 : 0.0
    }
    return floordiv
}

/// repr(float), as json.dumps writes it.
func pyFloatRepr(_ x: Double) -> String {
    if x.isNaN { return "NaN" }
    if x.isInfinite { return x < 0 ? "-Infinity" : "Infinity" }
    if x == 0 { return x.sign == .minus ? "-0.0" : "0.0" }
    var s = "\(abs(x))"                           // shortest round-trip digits
    var exp = 0
    if let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        exp = Int(s[s.index(after: e)...]) ?? 0
        s = String(s[..<e])
    }
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    let ip = String(parts[0])
    let fp = parts.count > 1 ? String(parts[1]) : ""
    var digits = Array(ip + fp)
    var decpt = ip.count + exp
    while digits.first == "0" { digits.removeFirst(); decpt -= 1 }
    while digits.last == "0" { digits.removeLast() }
    if digits.isEmpty { return x.sign == .minus ? "-0.0" : "0.0" }
    let n = digits.count
    var out: String
    if decpt <= -4 || decpt > 16 {
        let e = decpt - 1
        out = String(digits[0])
        if n > 1 { out += "." + String(digits[1...]) }
        out += "e" + (e < 0 ? "-" : "+") + (abs(e) < 10 ? "0" : "") + String(abs(e))
    } else if decpt <= 0 {
        out = "0." + String(repeating: "0", count: -decpt) + String(digits)
    } else if decpt >= n {
        out = String(digits) + String(repeating: "0", count: decpt - n) + ".0"
    } else {
        out = String(digits[0..<decpt]) + "." + String(digits[decpt...])
    }
    return (x < 0 ? "-" : "") + out
}

// MARK: - insertion-ordered dict (Python dict / Counter iteration order)

struct OrderedDict<K: Hashable, V> {
    private(set) var keys: [K] = []
    private var storage: [K: V] = [:]

    subscript(key: K) -> V? { storage[key] }
    var count: Int { keys.count }
    var isEmpty: Bool { keys.isEmpty }

    mutating func set(_ key: K, _ value: V) {
        if storage.updateValue(value, forKey: key) == nil { keys.append(key) }
    }

    mutating func setDefault(_ key: K, _ value: V) {
        if storage[key] == nil { set(key, value) }
    }

    func contains(_ key: K) -> Bool { storage[key] != nil }
}

extension OrderedDict where V == Int {
    mutating func add(_ key: K, _ n: Int = 1) { set(key, (storage[key] ?? 0) + n) }
    func get(_ key: K) -> Int { storage[key] ?? 0 }
}

/// Python's Counter for unordered uses.
struct Counter<K: Hashable> {
    var d: [K: Int] = [:]
    subscript(key: K) -> Int { d[key] ?? 0 }
    mutating func add(_ key: K, _ n: Int = 1) { d[key, default: 0] += n }
    var isEmpty: Bool { d.isEmpty }
    var count: Int { d.count }
}
