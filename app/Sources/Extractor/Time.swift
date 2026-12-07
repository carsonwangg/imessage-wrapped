// Time-zone-aware datetimes with the semantics of Python's datetime + zoneinfo:
// a wall-clock time plus `fold`, proleptic Gregorian calendar, offsets from the zone's rules.
import Foundation

let APPLE_EPOCH: Int64 = 978_307_200

func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
    let y = m <= 2 ? y0 - 1 : y0
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mp = (m + 9) % 12
    let doy = (153 * mp + 2) / 5 + d - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
}

func civilFromDays(_ z0: Int) -> (Int, Int, Int) {
    let z = z0 + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    return (m <= 2 ? y + 1 : y, m, d)
}

func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

func pad(_ v: Int, _ width: Int) -> String {
    let s = String(abs(v))
    return (v < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - s.count)) + s
}

/// "YYYY-MM-DD" for a day number (days since 1970-01-01), like date.isoformat().
func isoDate(days: Int) -> String {
    let (y, m, d) = civilFromDays(days)
    return pad(y, 4) + "-" + pad(m, 2) + "-" + pad(d, 2)
}

private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

func tzOffset(_ tz: TimeZone, utc: Int64) -> Int {
    tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(utc)))
}

/// The UTC offset zoneinfo gives a wall time (seconds since 1970 as if UTC) with this fold:
/// in a repeated hour fold 0 is the first occurrence; in a skipped hour fold 0 uses the
/// offset from before the transition and fold 1 the one after.
func resolveOffset(_ tz: TimeZone, wall: Int64, fold: Int) -> Int {
    let before = tzOffset(tz, utc: wall - 86_400)
    let after = tzOffset(tz, utc: wall + 86_400)
    let okBefore = tzOffset(tz, utc: wall - Int64(before)) == before
    let okAfter = after != before && tzOffset(tz, utc: wall - Int64(after)) == after
    if okBefore && okAfter { return fold == 0 ? before : after }
    if okBefore { return before }
    if okAfter { return after }
    return fold == 0 ? before : after
}

/// An aware datetime (wall time + fold + zone), like datetime(..., tzinfo=ZoneInfo(...)).
struct ZDT {
    let year: Int, month: Int, day: Int
    let hour: Int, minute: Int, second: Int, micro: Int
    let fold: Int
    let tz: TimeZone
    let offset: Int

    /// Local date as days since 1970-01-01 (date.toordinal() minus a constant).
    var days: Int { daysFromCivil(year, month, day) }
    var wallSeconds: Int64 {
        Int64(days) * 86_400 + Int64(hour * 3600 + minute * 60 + second)
    }
    /// date.weekday(): Monday is 0.
    var weekday: Int { (((days % 7) + 7) % 7 + 3) % 7 }

    /// datetime.timestamp()
    var timestamp: Double {
        Double((wallSeconds - Int64(offset)) * 1_000_000 + Int64(micro)) / 1e6
    }

    init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0,
         micro: Int = 0, fold: Int = 0, tz: TimeZone) {
        self.year = year; self.month = month; self.day = day
        self.hour = hour; self.minute = minute; self.second = second; self.micro = micro
        self.fold = fold; self.tz = tz
        let wall = Int64(daysFromCivil(year, month, day)) * 86_400 + Int64(hour * 3600 + minute * 60 + second)
        self.offset = resolveOffset(tz, wall: wall, fold: fold)
    }

    /// tz.fromutc(): the local time of a UTC instant, with fold set for repeated hours.
    static func fromUTC(seconds utc: Int64, micro: Int, tz: TimeZone) -> ZDT {
        let off = tzOffset(tz, utc: utc)
        let wall = utc + Int64(off)
        let fold = wall - Int64(resolveOffset(tz, wall: wall, fold: 0)) == utc ? 0 : 1
        let days = floorDiv(wall, 86_400)
        let secs = Int(wall - days * 86_400)
        let (y, m, d) = civilFromDays(Int(days))
        return ZDT(year: y, month: m, day: d, hour: secs / 3600, minute: (secs % 3600) / 60,
                   second: secs % 60, micro: micro, fold: fold, tz: tz)
    }

    /// datetime.fromtimestamp(t, tz): microseconds rounded half-even, as CPython does.
    static func fromTimestamp(_ t: Double, tz: TimeZone) -> ZDT {
        var ip = t.rounded(.towardZero)
        let frac = t - ip
        var us = (frac * 1e6).rounded(.toNearestOrEven)
        if us >= 1e6 {
            us -= 1e6
            ip += 1
        } else if us < 0 {
            us += 1e6
            ip -= 1
        }
        return fromUTC(seconds: Int64(ip), micro: Int(us), tz: tz)
    }

    /// datetime.now(tz) for a given instant (microseconds floored).
    static func fromDate(_ date: Date, tz: TimeZone) -> ZDT {
        let t = date.timeIntervalSince1970
        let s = t.rounded(.down)
        var us = Int(((t - s) * 1e6).rounded(.down))
        var sec = Int64(s)
        if us >= 1_000_000 { us -= 1_000_000; sec += 1 }
        return fromUTC(seconds: sec, micro: us, tz: tz)
    }

    /// shift_year() in metrics.py: replace(year=year + n), falling back to the 28th for Feb 29.
    func shiftYear(_ n: Int) -> ZDT {
        let y = year + n
        let d = (month == 2 && day == 29 && !isLeap(y)) ? 28 : day
        return ZDT(year: y, month: month, day: d, hour: hour, minute: minute, second: second,
                   micro: micro, fold: fold, tz: tz)
    }

    /// Comparison of two datetimes that share a tzinfo: Python compares wall times only.
    func wallLess(_ other: ZDT) -> Bool {
        (wallSeconds, micro) < (other.wallSeconds, other.micro)
    }

    /// isoformat(timespec="seconds")
    var isoSeconds: String {
        var s = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2) + "T"
            + pad(hour, 2) + ":" + pad(minute, 2) + ":" + pad(second, 2)
        let a = abs(offset)
        s += (offset < 0 ? "-" : "+") + pad(a / 3600, 2) + ":" + pad((a % 3600) / 60, 2)
        if a % 60 != 0 { s += ":" + pad(a % 60, 2) }
        return s
    }
}

/// queries.unix_to_apple_ns: int((ts - APPLE_EPOCH) * NS)
func unixToAppleNs(_ ts: Double) -> Int64 {
    Int64((ts - Double(APPLE_EPOCH)) * 1e9)
}

/// queries.apple_ns_to_unix for an integer: Python's int / int is correctly rounded even past
/// 2**53, so do the same here instead of converting to Double first.
func appleNsToUnix(_ ns: Int64) -> Double {
    let m = ns.magnitude
    if m < (UInt64(1) << 53) { return Double(ns) / 1e9 + Double(APPLE_EPOCH) }
    let billion: UInt64 = 1_000_000_000
    let a = m / billion, r = m % billion
    let bits = 64 - a.leadingZeroBitCount
    let s = 53 - bits
    let num = r << UInt64(s)
    var q = num / billion
    let rem = num % billion
    if 2 * rem > billion || (2 * rem == billion && q & 1 == 1) { q += 1 }
    let v = Double(a) + Double(q) * Double(sign: .plus, exponent: -s, significand: 1.0)
    return (ns < 0 ? -v : v) + Double(APPLE_EPOCH)
}

/// queries.apple_ns_to_unix for whatever SQLite returned (int, or real if the column held one).
func appleNsToUnix(_ v: SQLValue) -> Double? {
    switch v {
    case .int(let i): return appleNsToUnix(i)
    case .double(let d): return d / 1e9 + Double(APPLE_EPOCH)
    default: return nil
    }
}
