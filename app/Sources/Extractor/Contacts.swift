// Match Messages handles (phone numbers, emails) to AddressBook contacts, read-only
// (port of extractor/contacts.py).
import Foundation

/// E.164, assuming +1 when the country code is missing. nil if no digits.
func normalizePhone(_ raw: String?) -> String? {
    let s = pyStrip((raw ?? "").scalars)
    let digits = onlyDecimals(s)
    if digits.isEmpty { return nil }
    let plus: Unicode.Scalar = "+"
    if s.first == plus { return makeString([plus] + digits) }
    if hasPrefix(s, "00") && digits.count > 4 { return makeString([plus] + digits[2...]) }
    if digits.count == 10 { return "+1" + makeString(digits) }
    if digits.count == 11 && digits[0] == "1" { return makeString([plus] + digits) }
    return digits.count <= 6 ? makeString(digits) : makeString([plus] + digits)
}

func normalizeHandle(_ raw: String?) -> String {
    let h = pyStrip((raw ?? "").scalars)
    if h.contains("@") { return makeString(pyLower(h)) }
    if let n = normalizePhone(makeString(h)), !n.isEmpty { return n }
    return makeString(pyLower(h))
}

/// 2FA / shipping senders: all digits, 6 or fewer of them. Alphanumeric sender names
/// (no @, contains letters, e.g. 'USPS') are treated the same way.
func isShortCode(_ raw: String?) -> Bool {
    let h = pyStrip((raw ?? "").scalars)
    let bare = Array(h.drop(while: { $0 == "+" }))
    if !bare.isEmpty && bare.allSatisfy(pyIsDigitChar) { return bare.count <= 6 }
    return !h.contains("@") && h.contains(where: isAsciiLetter)
}

/// find_dbs: AddressBook-v22.abcddb at the top level, then Sources/*/AddressBook-v22.abcddb,
/// each group sorted by path.
func findContactDBs(_ contactsDir: String) -> [String] {
    let fm = FileManager.default
    let root = (contactsDir as NSString).expandingTildeInPath
    let name = "AddressBook-v22.abcddb"
    var found: [String] = []
    let direct = (root as NSString).appendingPathComponent(name)
    if fm.fileExists(atPath: direct) { found.append(direct) }
    let sources = (root as NSString).appendingPathComponent("Sources")
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: sources, isDirectory: &isDir), isDir.boolValue,
       let entries = try? fm.contentsOfDirectory(atPath: sources) {
        var subs: [String] = []
        for e in entries {
            let dir = (sources as NSString).appendingPathComponent(e)
            var d: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &d), d.boolValue else { continue }
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(name)) { subs.append(e) }
        }
        subs.sort(by: pyLess)
        found += subs.map { ((sources as NSString).appendingPathComponent($0) as NSString).appendingPathComponent(name) }
    }
    return found
}

final class Contacts {
    struct Record {
        let first: String, last: String, nick: String, org: String
    }

    private(set) var records: [String: Record] = [:]     // "i:pk" -> names
    private var byHandle: [BKey: String] = [:]           // normalized handle -> key
    private var byLast10: [BKey: String] = [:]           // last 10 digits -> key
    private(set) var meKey: String?
    private(set) var dbPaths: [String] = []              // index i -> the AddressBook it came from
    private var meHandles: Set<BKey> = []

    static func load(_ contactsDir: String) -> Contacts {
        let c = Contacts()
        c.dbPaths = findContactDBs(contactsDir)
        for (i, path) in c.dbPaths.enumerated() {
            guard let db = try? DB.openReadOnly(path) else { continue }
            defer { db.close() }
            // The Python raises on a database without these tables; skip it instead.
            try? c.loadOne(db, i)
        }
        return c
    }

    private func loadOne(_ db: DB, _ i: Int) throws {
        let cols = try db.columns("ZABCDRECORD")
        let meCol = cols.contains("ZCONTAINERWHERECONTACTISME") ? "ZCONTAINERWHERECONTACTISME" : "NULL"
        let nick = cols.contains("ZNICKNAME") ? "ZNICKNAME" : "NULL"
        let org = cols.contains("ZORGANIZATION") ? "ZORGANIZATION" : "NULL"
        for row in try db.query("SELECT Z_PK, ZFIRSTNAME, ZLASTNAME, \(nick), \(org), \(meCol) FROM ZABCDRECORD") {
            guard let pk = row[0].int else { continue }
            let key = "\(i):\(pk)"
            records[key] = Record(first: pyStrip(row[1].text ?? ""), last: pyStrip(row[2].text ?? ""),
                                  nick: pyStrip(row[3].text ?? ""), org: pyStrip(row[4].text ?? ""))
            if row[5].truthy && meKey == nil { meKey = key }
        }
        for row in try db.query("SELECT ZOWNER, ZFULLNUMBER FROM ZABCDPHONENUMBER") {
            guard let owner = row[0].int else { continue }
            addHandle("\(i):\(owner)", normalizePhone(row[1].text))
        }
        let emailCols = try db.columns("ZABCDEMAILADDRESS")
        let addr = emailCols.contains("ZADDRESSNORMALIZED") ? "COALESCE(ZADDRESSNORMALIZED, ZADDRESS)" : "ZADDRESS"
        for row in try db.query("SELECT ZOWNER, \(addr) FROM ZABCDEMAILADDRESS") {
            guard let owner = row[0].int else { continue }
            if let email = row[1].text, !email.isEmpty {
                addHandle("\(i):\(owner)", makeString(pyLower(pyStrip(email.scalars))))
            }
        }
    }

    private func addHandle(_ key: String, _ norm: String?) {
        guard let norm = norm, !norm.isEmpty, records[key] != nil else { return }
        let k = BKey(norm)
        if key == meKey { meHandles.insert(k) }
        if byHandle[k] == nil { byHandle[k] = key }
        let ns = norm.scalars
        let digits = onlyDecimals(ns)
        if !ns.contains("@") && digits.count >= 10 {
            let d10 = BKey(Array(digits.suffix(10)))
            if byLast10[d10] == nil { byLast10[d10] = key }
        }
    }

    func lookup(_ handleId: String?) -> String? {
        let norm = normalizeHandle(handleId)
        if let k = byHandle[BKey(norm)] { return k }
        let ns = norm.scalars
        let digits = onlyDecimals(ns)
        if !ns.contains("@") && digits.count >= 10 {
            return byLast10[BKey(Array(digits.suffix(10)))]
        }
        return nil
    }

    func isMe(_ handleId: String?) -> Bool {
        if meHandles.contains(BKey(normalizeHandle(handleId))) { return true }
        return meKey != nil && lookup(handleId) == meKey
    }

    func ownerFirstName() -> String? {
        guard let k = meKey, let r = records[k], !r.first.isEmpty else { return nil }
        return r.first
    }

    /// Lower-case first/last/nick names of every contact, kept out of the word stats.
    func allNameTokens() -> Set<String> {
        var out = Set<String>()
        for rec in records.values {
            for part in [rec.first, rec.last, rec.nick] {
                var cur = Scalars()
                for c in pyLower(part.scalars) {
                    if isAsciiLower(c) {
                        cur.append(c)
                    } else if !cur.isEmpty {
                        out.insert(makeString(cur))
                        cur.removeAll()
                    }
                }
                if !cur.isEmpty { out.insert(makeString(cur)) }
            }
        }
        return out
    }
}
