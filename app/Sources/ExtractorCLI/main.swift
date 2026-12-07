// Test CLI for the Swift extractor, mirroring the wrapped.py flags the tests use:
//   wrapped-cli [--db PATH] [--contacts-dir DIR] [--year N] [--with-text]
//               [--now ISO] [--tz IANA] [--out FILE]
// Without --out the JSON goes to stdout. Exits 2 if chat.db can't be opened.
import Foundation

let FDA_HELP = """
Couldn't open the Messages database (%@).

macOS only lets apps read it with Full Disk Access. To allow it for this run:
  System Settings > Privacy & Security > Full Disk Access > turn on your terminal app,
  then quit and reopen the terminal and run this again.
Switch it back off when you're done.

"""

func fail(_ msg: String, _ code: Int32 = 64) -> Never {
    FileHandle.standardError.write(Data(("wrapped-cli: " + msg + "\n").utf8))
    exit(code)
}

/// datetime.fromisoformat (Python 3.9 forms, plus a trailing Z), resolved in `tz` the way
/// wrapped.py does: naive -> replace(tzinfo=tz), aware -> astimezone(tz).
func parseNow(_ s: String, tz: TimeZone) -> ZDT? {
    let c = Array(s.utf8)
    func num(_ from: Int, _ len: Int) -> Int? {
        guard from + len <= c.count else { return nil }
        var v = 0
        for b in c[from..<(from + len)] {
            guard b >= 48 && b <= 57 else { return nil }
            v = v * 10 + Int(b - 48)
        }
        return v
    }
    guard c.count >= 10, let y = num(0, 4), c[4] == UInt8(ascii: "-"), let mo = num(5, 2),
          c[7] == UInt8(ascii: "-"), let d = num(8, 2), (1...12).contains(mo), d >= 1 else { return nil }
    let monthDays = [31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard d <= monthDays[mo - 1] else { return nil }
    var h = 0, mi = 0, sec = 0, us = 0
    var offset: Int? = nil
    if c.count > 10 {
        var t = Array(c[11...])
        // split off a time zone
        if t.last == UInt8(ascii: "Z") {
            offset = 0
            t.removeLast()
        } else if let p = t.firstIndex(where: { $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-") }) {
            let sign = t[p] == UInt8(ascii: "-") ? -1 : 1
            let z = String(decoding: t[(p + 1)...], as: UTF8.self).split(separator: ":")
            guard z.count >= 2, z.count <= 3, let zh = Int(z[0]), let zm = Int(z[1]) else { return nil }
            let zs = z.count == 3 ? Int(Double(z[2]) ?? -1) : 0
            guard zs >= 0 else { return nil }
            offset = sign * (zh * 3600 + zm * 60 + zs)
            t = Array(t[..<p])
        }
        let ts = String(decoding: t, as: UTF8.self)
        let parts = ts.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), let hh = Int(parts[0]), parts[0].count == 2 else { return nil }
        h = hh
        if parts.count >= 2 {
            guard parts[1].count == 2, let m = Int(parts[1]) else { return nil }
            mi = m
        }
        if parts.count == 3 {
            let sp = parts[2].split(separator: ".", omittingEmptySubsequences: false)
            guard sp[0].count == 2, let ss = Int(sp[0]) else { return nil }
            sec = ss
            if sp.count == 2 {
                guard sp[1].count == 3 || sp[1].count == 6, let f = Int(sp[1]) else { return nil }
                us = sp[1].count == 3 ? f * 1000 : f
            }
        }
        guard h < 24, mi < 60, sec < 60 else { return nil }
    }
    if let off = offset {
        let wall = Int64(daysFromCivil(y, mo, d)) * 86_400 + Int64(h * 3600 + mi * 60 + sec)
        return ZDT.fromUTC(seconds: wall - Int64(off), micro: us, tz: tz)
    }
    return ZDT(year: y, month: mo, day: d, hour: h, minute: mi, second: sec, micro: us, fold: 0, tz: tz)
}

func writePrivate(_ path: String, _ data: Data) {
    let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    guard fd >= 0 else { fail("can't write \(path): \(String(cString: strerror(errno)))", 1) }
    defer { close(fd) }
    fchmod(fd, 0o600)
    data.withUnsafeBytes { buf in
        var off = 0
        while off < buf.count {
            let n = write(fd, buf.baseAddress! + off, buf.count - off)
            if n <= 0 { fail("write failed: \(String(cString: strerror(errno)))", 1) }
            off += n
        }
    }
}

/// Test hook: `wrapped-cli --eval FILE` reads a JSON list of [function, argument] string pairs
/// and prints the result of each, so the parity tests can compare the string and number
/// helpers against the Python ones on many inputs. Floats come back as repr() strings.
func evalOne(_ fn: String, _ arg: String) -> J {
    func strs(_ xs: [Scalars]) -> J { .arr(xs.map { .str(makeString($0)) }) }
    func hexBytes(_ h: String) -> [UInt8] {
        var out: [UInt8] = []
        var it = Array(h.utf8).makeIterator()
        while let a = it.next(), let b = it.next() {
            out.append(UInt8(String(decoding: [a, b], as: UTF8.self), radix: 16) ?? 0)
        }
        return out
    }
    switch fn {
    case "tokens": return .arr(tokens(cleanText(arg)).map { .str($0) })
    case "emoji": return strs(findEmoji(arg.scalars))
    case "laughs":
        let ws = WordStats(excludeNames: [])
        ws.add(arg.scalars, fromMe: true)
        return ws.laughCounts()
    case "clean": return .str(makeString(cleanText(arg)))
    case "lower": return .str(pyLower(arg))
    case "upper": return .str(makeString(pyUpper(arg.scalars)))
    case "strip": return .str(pyStrip(arg))
    case "normalize_phone": return .opt(normalizePhone(arg))
    case "normalize_handle": return .str(normalizeHandle(arg))
    case "is_short_code": return .bool(isShortCode(arg))
    case "mask": return .str(mask(arg))
    case "decode": return .opt(decodeAttributedBody(hexBytes(arg)))
    case "round0": return .int(pyRound0(Double(arg)!))
    case "round1": return .str(pyFloatRepr(pyRound(Double(arg)!, 1)))
    case "round2": return .str(pyFloatRepr(pyRound(Double(arg)!, 2)))
    case "repr": return .str(pyFloatRepr(Double(arg)!))
    case "ns_to_unix": return .str(pyFloatRepr(appleNsToUnix(Int64(arg)!)))
    case "floordiv":
        let p = arg.split(separator: " ").map { Double($0)! }
        return .str(pyFloatRepr(pyFloorDiv(p[0], p[1])))
    default: return .null
    }
}

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--eval" {
    guard let data = FileManager.default.contents(atPath: CommandLine.arguments[2]),
          let items = try? JSONSerialization.jsonObject(with: data) as? [[String]] else {
        fail("--eval: expected a JSON list of [function, argument] pairs")
    }
    print(jsonDumps(.arr(items.map { evalOne($0[0], $0[1]) })))
    exit(0)
}

var dbPath = "~/Library/Messages/chat.db"
var contactsDir = "~/Library/Application Support/AddressBook"
var year: Int? = nil
var withText = false
var nowArg: String? = nil
var tzArg: String? = nil
var outPath: String? = nil
var photosRaw = false   // test-only: report which contact photos were found, as raw:<bytes>:<first 4 bytes hex>

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    func value() -> String {
        guard !args.isEmpty else { fail("\(a) needs a value") }
        return args.removeFirst()
    }
    switch a {
    case "--db": dbPath = value()
    case "--contacts-dir": contactsDir = value()
    case "--year":
        let v = value()
        guard let y = Int(v) else { fail("--year: invalid int value: '\(v)'") }
        year = y
    case "--with-text": withText = true
    case "--now": nowArg = value()
    case "--tz": tzArg = value()
    case "--out": outPath = value()
    case "--photos-raw": photosRaw = true
    case "-h", "--help":
        print("usage: wrapped-cli [--db PATH] [--contacts-dir DIR] [--year N] [--with-text] [--now ISO] [--tz IANA] [--out FILE]")
        exit(0)
    default: fail("unrecognized argument: \(a)")
    }
}

let tz: TimeZone
if let name = tzArg {
    guard let z = TimeZone(identifier: name) else { fail("unknown time zone: \(name)") }
    tz = z
} else {
    tz = TimeZone.current
}

let now: ZDT
if let s = nowArg {
    guard let n = parseNow(s, tz: tz) else { fail("--now: invalid isoformat string: '\(s)'") }
    now = n
} else {
    now = ZDT.fromDate(Date(), tz: tz)
}

let options = ExtractOptions(dbPath: dbPath, contactsDir: contactsDir, year: year, withText: withText, timeZone: tz,
                             photoEncoder: photosRaw ? { d in "raw:\(d.count):" + d.prefix(4).map { String(format: "%02x", $0) }.joined() } : nil)
do {
    let stats = try extractStats(options, now: now, tzName: tzArg)
    let data = Data((jsonDumps(stats) + "\n").utf8)
    if let out = outPath {
        writePrivate(out, data)
        let y = (year ?? 0) != 0 ? year! : now.year
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.groupingSeparator = ","
        fmt.usesGroupingSeparator = true
        let total = fmt.string(from: NSNumber(value: totalMessages(stats))) ?? String(totalMessages(stats))
        print("Done: \(total) messages counted for \(y)\(withText ? " (with word stats)" : "").")
    } else {
        FileHandle.standardOutput.write(data)
    }
} catch ExtractError.cannotOpenMessages(let path) {
    FileHandle.standardError.write(Data(String(format: FDA_HELP, path).utf8))
    exit(2)
} catch {
    fail("\(error)", 1)
}
