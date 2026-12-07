// Compute every stats.json section from chat.db + AddressBook, per METRICS.md
// (port of extractor/metrics.py). Tie-breaks, iteration orders, the order in which person
// ids are handed out, and int-vs-float results all follow the Python exactly.
import Foundation

let CONV_GAP = 4.0 * 3600          // a new conversation starts after 4h of silence
let REPLY_WINDOW = 24.0 * 3600     // a reply has to come within 24h
let DOUBLE_TEXT_MIN = 30.0 * 60    // a double text is a new message of yours 30+ min after your last
let QUIET = 30.0 * 60              // reply times only count texts that came after 30+ min of quiet
let MIN_PERSON = 50                // per-person stats need 50+ messages exchanged
let URL_BALLOON = "com.apple.messages.URLBalloonProvider"
let TAPBACK_EMOJI: [Int: String] = [0: "\u{2764}\u{FE0F}", 1: "\u{1F44D}", 2: "\u{1F44E}",
                                    3: "\u{1F602}", 4: "\u{203C}\u{FE0F}", 5: "\u{2753}"]

let SELF_KEY = BKey("self")

// MARK: - helpers

struct Msg {
    let rowid: Int64
    let t: Double
    let me: Bool
    let person: BKey?
    let chat: Int64
    let group: Bool
    let audio: Bool
    let balloon: String?
    let local: ZDT
    let day: Int        // local date, days since 1970-01-01
}

func mask(_ handleId: String?) -> String {
    let h = (handleId ?? "").scalars
    if h.contains("@") { return "Unknown email" }
    let digits = onlyDecimals(h)
    return digits.count >= 4 ? "(\u{2022}\u{2022}\u{2022}) \u{2022}\u{2022}\u{2022}-" + makeString(digits.suffix(4)) : "Unknown"
}

/// statistics.median
func median(_ xs: [Double]) -> Double? {
    if xs.isEmpty { return nil }
    let s = xs.sorted()
    let n = s.count
    return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

func pct(_ part: Int, _ whole: Int, _ digits: Int = 0) -> Num {
    if whole == 0 { return .i(0) }
    let v = Double(part) / Double(whole) * 100
    return digits == 0 ? .i(pyRound0(v)) : .d(pyRound(v, digits))
}

func pctInt(_ part: Int, _ whole: Int) -> Int {
    whole == 0 ? 0 : pyRound0(Double(part) / Double(whole) * 100)
}

/// Longest run of consecutive days in a sorted list: (length, start, end).
func longestRun(_ days: [Int]) -> (Int, Int?, Int?) {
    var best: (Int, Int?, Int?) = (0, nil, nil)
    var runStart: Int? = nil
    var prev: Int? = nil
    var n = 0
    for d in days {
        if let p = prev, d - p == 1 {
            n += 1
        } else {
            n = 1
            runStart = d
        }
        if n > best.0 { best = (n, runStart, d) }
        prev = d
    }
    return best
}

func clockLabel(_ h: Int) -> String {
    if 5 <= h && h <= 9 { return "early_bird" }
    if 10 <= h && h <= 16 { return "nine_to_five" }
    if 17 <= h && h <= 21 { return "evening" }
    return "night_owl"
}

/// A tapback target: the reacted-to message's ROWID, or the raw guid text, or NULL.
/// Python treats an int and an equal float as the same dict key; so do we.
enum TargetKey: Hashable {
    case null
    case num(Double)
    case int(Int64)
    case text(BKey)
    case blob([UInt8])

    init(_ v: SQLValue) {
        switch v {
        case .null: self = .null
        case .int(let i): self = .int(i)
        case .double(let d):
            if d == d.rounded(), abs(d) < 9.2e18 { self = .int(Int64(d)) } else { self = .num(d) }
        case .text(let s): self = .text(BKey(s))
        case .blob(let b): self = .blob(b)
        }
    }
}

struct TapEvent {
    let typ: Int64
    let emoji: BKey?
    let reactor: BKey?      // "me" or a person key (nil: unknown handle)
    let target: TargetKey
    let targetMine: Bool    // target_is_from_me == 1
}

struct Standing {
    let base: Int
    let emoji: BKey?
    let reactor: BKey?
    let targetMine: Bool
}

let ME_REACTOR = BKey("me")

/// Removals (3000+) cancel additions of the same type, reactor and target. Each
/// (type, emoji, reactor, target) counts at most once.
func netTapbacks(_ events: [TapEvent]) -> [Standing] {
    struct Key: Hashable {
        let base: Int
        let emoji: BKey?
        let reactor: BKey?
        let target: TargetKey
    }
    var net = OrderedDict<Key, (Int, Bool)>()
    for ev in events {
        let base = Int(ev.typ % 1000)
        if base > 6 { continue }
        let key = Key(base: base, emoji: base == 6 ? ev.emoji : nil, reactor: ev.reactor, target: ev.target)
        let rec = net[key] ?? (0, ev.targetMine)
        net.set(key, (max(0, min(1, rec.0 + (ev.typ >= 3000 ? -1 : 1))), rec.1))
    }
    return net.keys.compactMap { k in
        let v = net[k]!
        return v.0 > 0 ? Standing(base: k.base, emoji: k.emoji, reactor: k.reactor, targetMine: v.1) : nil
    }
}

// MARK: - people

final class People {
    struct Info {
        let first: String
        let last: String
        let known: Bool
        let short: Bool
    }

    let contacts: Contacts
    private(set) var info: [BKey: Info] = [:]
    private var ofHandleId: [Int64: BKey] = [:]

    init(_ handles: [(Int64, String?)], _ contacts: Contacts) {
        self.contacts = contacts
        for (rowid, hid) in handles {
            ofHandleId[rowid] = key(hid)
        }
    }

    private func key(_ hid: String?) -> BKey {
        if contacts.isMe(hid) { return SELF_KEY }
        if let c = contacts.lookup(hid) {
            let k = BKey("c:" + c)
            if info[k] == nil, let rec = contacts.records[c] {
                let first = [rec.first, rec.nick, rec.last, rec.org].first(where: { !$0.isEmpty }) ?? "Contact"
                info[k] = Info(first: first, last: rec.first.isEmpty ? "" : rec.last, known: true, short: false)
            }
            return k
        }
        let k = BKey("h:" + normalizeHandle(hid))
        if info[k] == nil {
            info[k] = Info(first: mask(hid), last: "", known: false, short: isShortCode(hid))
        }
        return k
    }

    func ofHandle(_ rowid: Int64?) -> BKey? {
        guard let r = rowid else { return nil }
        return ofHandleId[r]
    }

    func eligible(_ key: BKey?) -> Bool {
        guard let k = key, k != SELF_KEY, let i = info[k] else { return false }
        return !i.short
    }

    /// Eligible and in your contacts: the only people the story names.
    func named(_ key: BKey?) -> Bool {
        guard eligible(key), let k = key else { return false }
        return info[k]!.known
    }
}

/// Person refs: {id, name, initials, known, hue}. ids are indexes, not hashes.
final class Refs {
    let people: People
    private(set) var ids: [BKey: Int] = [:]
    private(set) var emitted: [Int: BKey] = [:]          // the people the stats actually mention
    private var dupFirst = Set<BKey>()

    init(_ people: People, _ order: [BKey]) {
        self.people = people
        var firsts = Counter<BKey>()
        for k in order {
            if let i = people.info[k], i.known { firsts.add(BKey(i.first)) }
        }
        dupFirst = Set(firsts.d.filter { $0.value > 1 }.map { $0.key })
        for k in order { _ = id(k) }
    }

    @discardableResult
    private func id(_ key: BKey) -> Int {
        if let v = ids[key] { return v }
        let v = ids.count + 1
        ids[key] = v
        return v
    }

    func name(_ key: BKey) -> String {
        if key == SELF_KEY { return "You" }
        guard let i = people.info[key] else { return "Unknown" }
        if i.known && dupFirst.contains(BKey(i.first)) && !i.last.isEmpty {
            return i.first + " " + makeString(pyUpper([i.last.scalars[0]])) + "."
        }
        return i.first
    }

    func ref(_ key: BKey?) -> J {
        guard let key = key else { return .null }   // the Python would raise here
        if key == SELF_KEY { return .str("self") }
        let n = id(key)
        guard let i = people.info[key] else { return .null }
        emitted[n] = key
        let initials = i.known ? makeString(pyUpper(Array(i.first.scalars.prefix(1)) + Array(i.last.scalars.prefix(1)))) : "#"
        return .obj([("id", .str("p_" + pad(n, 2))), ("name", .str(name(key))), ("initials", .str(initials)),
                     ("known", .bool(i.known)), ("hue", .int((n * 137) % 360))])
    }
}

// MARK: - compute

func computeStats(db: DB, contacts: Contacts, year: Int, now: ZDT, tz: TimeZone, tzName: String,
                  withText: Bool, photo: ((String) -> String?)? = nil) throws -> J {
    let schema = try Schema(db)
    let start = ZDT(year: year, month: 1, day: 1, tz: tz)
    let nextYear = ZDT(year: year + 1, month: 1, day: 1, tz: tz)
    let end = nextYear.wallLess(now) ? nextYear : now          // min(now, next Jan 1)
    let pStart = start.shiftYear(-1), pEnd = end.shiftYear(-1)
    let sNs = unixToAppleNs(start.timestamp), eNs = unixToAppleNs(end.timestamp)
    let psNs = unixToAppleNs(pStart.timestamp), peNs = unixToAppleNs(pEnd.timestamp)
    let endTs = end.timestamp

    var earliestCache: [Int64: SQLValue]? = nil
    func earliestPerChat() throws -> [Int64: SQLValue] {       // one all-time scan, only if needed
        if let e = earliestCache { return e }
        let e = try Queries.earliestPerChat(db, schema)
        earliestCache = e
        return e
    }

    let handles = try Queries.handles(db)
    let chats = try Queries.chats(db)
    let members = try Queries.chatMembers(db)
    let people = People(handles, contacts)

    var chatInfo: [Int64: (Bool, BKey?)] = [:]
    for (cid, chat) in chats {
        let isGroup: Bool
        switch chat.style {
        case .int(let v): isGroup = v == 43
        case .double(let v): isGroup = v == 43
        default: isGroup = false
        }
        var dm: BKey? = nil
        if !isGroup, let mem = members[cid], !mem.isEmpty {
            dm = people.ofHandle(mem[0])
        }
        chatInfo[cid] = (isGroup, dm)
    }

    func load(_ rows: [[SQLValue]]) -> [Msg] {
        var out: [Msg] = []
        out.reserveCapacity(rows.count)
        for r in rows {
            guard let rowid = r[0].int, let cid = r[4].int, let t = appleNsToUnix(r[1]) else { continue }
            let me = r[2].truthy
            let (isGroup, dm) = chatInfo[cid] ?? (false, nil)
            let person: BKey?
            if isGroup {
                person = me ? nil : people.ofHandle(r[3].int)
            } else {
                person = dm ?? people.ofHandle(r[3].int)
            }
            let local = ZDT.fromTimestamp(t, tz: tz)
            out.append(Msg(rowid: rowid, t: t, me: me, person: person, chat: cid, group: isGroup,
                           audio: r[5].truthy, balloon: r[6].text, local: local, day: local.days))
        }
        return out
    }

    let msgs = load(try Queries.messages(db, schema, sNs, eNs))
    let prev = load(try Queries.messages(db, schema, psNs, peNs))
    var byRowid: [Int64: Int] = [:]
    for (i, m) in msgs.enumerated() { byRowid[m.rowid] = i }

    func rank(_ window: [Msg]) -> ([BKey], Counter<BKey>, Counter<BKey>, Int) {
        var sentTo = Counter<BKey?>(), dmEx = Counter<BKey>(), dmSent = Counter<BKey>()
        for m in window {
            if m.group {
                if m.me {
                    for h in members[m.chat] ?? [] { sentTo.add(people.ofHandle(h)) }
                }
            } else if let p = m.person {
                dmEx.add(p)
                if m.me {
                    dmSent.add(p)
                    sentTo.add(p)
                }
            }
        }
        var keySet = Set<BKey>(dmEx.d.keys)
        for k in sentTo.d.keys { if let k = k { keySet.insert(k) } }
        var keys = Array(keySet).filter { people.eligible($0) && sentTo[$0] > 0 }
        let everyone = keys.count
        keys = keys.filter { people.info[$0]!.known }
        keys.sort { a, b in
            if dmEx[a] != dmEx[b] { return dmEx[a] > dmEx[b] }
            let fa = people.info[a]!.first, fb = people.info[b]!.first
            if !pyEq(fa, fb) { return pyLess(fa, fb) }
            return a < b
        }
        return (keys, dmEx, dmSent, everyone)
    }

    let (ranked, dmEx, dmSent, peopleCount) = rank(msgs)
    var rankedIndex: [BKey: Int] = [:]
    for (i, k) in ranked.enumerated() { rankedIndex[k] = i }
    let refs = Refs(people, ranked)

    func groupName(_ cid: Int64) -> String {
        let name = chats[cid]?.displayName ?? ""
        let stripped = pyStrip(name)
        if !stripped.isEmpty { return stripped }
        let others = (members[cid] ?? []).compactMap { people.ofHandle($0) }.filter { $0 != SELF_KEY }
        let names = others.filter { people.named($0) }.map { refs.name($0) }
        let shown = ["You"] + names.prefix(2)
        let extra = others.count - shown.count + 1
        return shown.joined(separator: ", ") + (extra > 0 ? " +\(extra)" : "")
    }

    func chatName(_ cid: Int64) -> String {
        let (isGroup, dm) = chatInfo[cid] ?? (false, nil)
        if isGroup { return groupName(cid) }
        if let d = dm, d != SELF_KEY { return refs.name(d) }
        return dm == SELF_KEY ? "You" : "Unknown"
    }

    /// Person ref for a DM, or the group's name for a group.
    func recipient(_ m: Msg) -> J {
        if m.group { return .str(groupName(m.chat)) }
        return m.person != nil ? refs.ref(m.person) : .str("Unknown")
    }

    // per-person DM timelines and per-chat timelines
    var dmTl: [BKey: [Msg]] = [:]
    var chatTl: [Int64: [Msg]] = [:]
    for m in msgs {
        chatTl[m.chat, default: []].append(m)
        if !m.group, let p = m.person { dmTl[p, default: []].append(m) }
    }

    let sent = msgs.filter { $0.me }.count
    let received = msgs.count - sent
    let total = msgs.count
    var out: [String: J] = [:]

    // ---- meta
    out["meta"] = .obj([
        ("schema", .int(1)), ("year", .int(year)),
        ("window_start", .str(start.isoSeconds)), ("window_end", .str(end.isoSeconds)),
        ("timezone", .str(tzName)), ("text_mode", .bool(withText)),
        ("owner_name", .opt(contacts.ownerFirstName())),
        ("earliest_in_window", msgs.isEmpty ? .null : .str(msgs[0].local.isoSeconds)),
    ])

    // ---- text mode: read text once, in memory; keep only totals
    let firstSent = msgs.first(where: { $0.me })
    var firstText: Scalars? = nil
    var words: WordStats? = nil
    var longest: (Int, Msg)? = nil
    var styles: [BKey: Style] = [:]
    if withText {
        let ws = WordStats(excludeNames: contacts.allNameTokens())
        words = ws
        try Queries.texts(db, schema, sNs, eNs) { row in
            guard let rowid = row[0].int, let idx = byRowid[rowid] else { return }
            let m = msgs[idx]
            let me = row[1].truthy
            let s = cleanText(messageText(row[2], row[3]))
            ws.add(s, fromMe: me)
            if let who = me ? SELF_KEY : m.person, !s.isEmpty {
                let st = styles[who] ?? Style()
                styles[who] = st
                st.add(s)
            }
            if me {
                if let fs = firstSent, rowid == fs.rowid { firstText = s }
                if !s.isEmpty && (longest == nil || s.count > longest!.0) { longest = (s.count, m) }
            }
        }
    }

    // ---- 1. intro
    if let fs = firstSent {
        var f: [(String, J)] = [("person", recipient(fs)), ("at", .str(fs.local.isoSeconds)), ("is_group", .bool(fs.group))]
        if withText { f.append(("text", .str(makeString((firstText ?? []).prefix(80))))) }
        out["intro"] = section(true, [("first_sent", .obj(f))])
    } else {
        out["intro"] = section(false)
    }

    // ---- 2. totals
    let days = end.days - start.days + 1
    var dayTotals = Counter<Int>()
    for m in msgs { dayTotals.add(m.day) }
    let busiest = dayTotals.d.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }
    var busiestDay: J = .null
    if let b = busiest {
        var perChat = OrderedDict<Int64, Int>()
        for m in msgs where m.day == b.key { perChat.add(m.chat) }
        var top: Int64? = nil
        for c in perChat.keys where top == nil || perChat.get(c) > perChat.get(top!) { top = c }
        busiestDay = .obj([("date", .str(isoDate(days: b.key))), ("count", .int(b.value)),
                           ("top_chat", .str(chatName(top!)))])
    }
    let changePct: J = prev.isEmpty ? .null
        : .int(pyRound0(Double(total - prev.count) / Double(prev.count) * 100))
    out["totals"] = section(total >= 100, [
        ("sent", .int(sent)), ("received", .int(received)), ("total", .int(total)),
        ("prev_total", .int(prev.count)), ("change_pct", changePct),
        ("per_day", .double(pyRound(Double(total) / Double(max(days, 1)), 1))),
        ("people", .int(peopleCount)), ("busiest_day", busiestDay),
    ])

    // ---- 3. top 5
    let allRankedDm = ranked.reduce(0) { $0 + dmEx[$1] }
    let top = Array(ranked.filter { dmEx[$0] >= MIN_PERSON }.prefix(5))
    var items: [J] = []
    for (i, k) in top.enumerated() {
        var hours = [Int](repeating: 0, count: 24)
        for m in dmTl[k] ?? [] { hours[m.local.hour] += 1 }
        let present = (0..<24).filter { hours[$0] > 0 }
        let topHour = present.min { a, b in hours[a] != hours[b] ? hours[a] > hours[b] : a < b }
        items.append(.obj([
            ("rank", .int(i + 1)), ("person", refs.ref(k)), ("exchanged", .int(dmEx[k])),
            ("sent", .int(dmSent[k])), ("received", .int(dmEx[k] - dmSent[k])),
            ("share_pct", pct(dmEx[k], allRankedDm, 1).json), ("top_hour", .opt(topHour)),
        ]))
    }
    out["top_people"] = section(items.count >= 3, [("items", .arr(items))])

    // ---- 4. number one
    if items.count >= 3 {
        let k = top[0]
        let tl = dmTl[k] ?? []
        let myDmSent = msgs.filter { $0.me && !$0.group }.count
        let mineDays = Set(tl.filter { $0.me }.map { $0.day })
        let theirDays = Set(tl.filter { !$0.me }.map { $0.day })
        let both = mineDays.intersection(theirDays).sorted()
        let (n, s, e) = longestRun(both)
        var perDay = Counter<Int>()
        for m in tl { perDay.add(m.day) }
        let bd = perDay.d.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }!
        let earliest = try earliestPerChat()
        var firstEver: SQLValue? = nil
        for (c, (g, dm)) in chatInfo where !g && dm == k {
            guard let v = earliest[c], v != .null else { continue }
            if firstEver == nil || sqlLess(v, firstEver!) { firstEver = v }
        }
        let since: J = firstEver.flatMap { appleNsToUnix($0) }.map { .int(ZDT.fromTimestamp($0, tz: tz).year) } ?? .null
        out["number_one"] = section(true, [
            ("person", refs.ref(k)), ("share_of_sent_pct", pct(dmSent[k], myDmSent, 1).json),
            ("streak", .obj([("days", .int(n)), ("start", s.map { .str(isoDate(days: $0)) } ?? .null),
                             ("end", e.map { .str(isoDate(days: $0)) } ?? .null)])),
            ("late_night_pct", .int(pctInt(tl.filter { $0.local.hour < 5 }.count, tl.count))),
            ("biggest_day", .obj([("date", .str(isoDate(days: bd.key))), ("count", .int(bd.value))])),
            ("texting_since", since),
        ])
    } else {
        out["number_one"] = section(false)
    }

    // ---- 5. groups
    let myGroupSent = msgs.filter { $0.me && $0.group }.count
    var active: [Int64: [Msg]] = [:]
    for (c, tl) in chatTl where (chatInfo[c]?.0 ?? false) && tl.count >= 10 { active[c] = tl }
    if !active.isEmpty {
        let cid = active.keys.max { a, b in
            active[a]!.count != active[b]!.count ? active[a]!.count < active[b]!.count : a > b
        }!
        let tl = active[cid]!
        var counts = OrderedDict<BKey?, Int>()
        for m in tl where m.me || m.person != nil { counts.add(m.me ? SELF_KEY : m.person) }
        for h in members[cid] ?? [] { counts.setDefault(people.ofHandle(h), 0) }
        let mine = counts.get(SELF_KEY)
        var loudest: BKey?? = nil
        for k in counts.keys where k == SELF_KEY || people.named(k) {
            guard let cur = loudest else { loudest = .some(k); continue }
            let a = (counts.get(k), k == SELF_KEY), b = (counts.get(cur), cur == SELF_KEY)
            if a.0 > b.0 || (a.0 == b.0 && a.1 && !b.1) { loudest = .some(k) }
        }
        let yourRank = 1 + counts.keys.filter { $0 != SELF_KEY && counts.get($0) > mine }.count
        // who talks the most: the top 3, plus you if you're not in it
        let board = counts.keys.compactMap { $0 }.sorted { a, b in
            let ca = counts.get(a), cb = counts.get(b)
            if ca != cb { return ca > cb }
            if (a == SELF_KEY) != (b == SELF_KEY) { return a == SELF_KEY }
            return a < b
        }
        let leaderboard: [J] = board.enumerated().filter { $0.offset < 3 || $0.element == SELF_KEY }.map { e in
            let k = e.element
            return .obj([("rank", .int(e.offset + 1)),
                         ("person", k == SELF_KEY || people.named(k) ? refs.ref(k) : .null),
                         ("messages", .int(counts.get(k))), ("pct", pct(counts.get(k), tl.count, 1).json)])
        }
        let name = groupName(cid)
        // the five busiest groups, most messages first (ties: the older chat first)
        let ranked = active.keys.sorted { a, b in
            active[a]!.count != active[b]!.count ? active[a]!.count > active[b]!.count : a < b
        }.prefix(5)
        out["groups"] = section(true, [
            ("count_active", .int(active.count)),
            ("top", .obj([("name", .str(name)), ("messages", .int(tl.count)),
                          ("members", .int((members[cid] ?? []).count + 1)), ("your_rank", .int(yourRank)),
                          ("your_share_pct", pct(mine, tl.count, 1).json), ("loudest", refs.ref(loudest ?? nil)),
                          ("leaderboard", .arr(leaderboard))])),
            ("ranked", .arr(ranked.map { c -> J in
                let g = active[c]!
                return .obj([("name", .str(groupName(c))), ("messages", .int(g.count)),
                             ("members", .int((members[c] ?? []).count + 1)),
                             ("your_share_pct", pct(g.filter { $0.me }.count, g.count, 1).json)])
            })),
            ("group_share_of_sent_pct", .int(pctInt(myGroupSent, sent))),
        ])
    } else {
        out["groups"] = section(false)
    }

    // ---- 6. clock + topography
    var hours = [Int](repeating: 0, count: 24)
    var weekHour = [[Int]](repeating: [Int](repeating: 0, count: 24), count: 7)
    var grid = [Int](repeating: 0, count: 366 * 24)
    var lateSent = 0
    for m in msgs {
        let h = m.local.hour
        hours[h] += 1
        weekHour[m.local.weekday][h] += 1
        var idx = (m.day - start.days) * 24 + h
        if idx < 0 { idx += grid.count }                       // Python's negative indexing
        if idx >= 0 && idx < grid.count { grid[idx] += 1 }
        if m.me && h < 5 { lateSent += 1 }
    }
    let peak = (0..<24).min { a, b in hours[a] != hours[b] ? hours[a] > hours[b] : a < b }!
    let lateNightPct = pctInt(lateSent, sent)
    out["clock"] = section(total >= 100, [
        ("hours", .arr(hours.map { .int($0) })), ("peak_hour", .int(peak)), ("late_night_pct", .int(lateNightPct)),
        ("label", .str(clockLabel(peak))), ("week_hour", .arr(weekHour.map { .arr($0.map { .int($0) }) })),
    ])
    out["topography"] = section(total >= 100, [("days", .int(366)), ("hours", .int(24)), ("grid", .arr(grid.map { .int($0) }))])

    // ---- 7. replies
    // A turn is a run of texts from one side with no 4-hour gap. Reply times only count
    // answers to a turn that came after 30+ minutes of quiet, so fast back-and-forth doesn't
    // set the number. An opener is a turn that starts a conversation; it's ignored when the
    // other side doesn't answer within a day.
    var myLat: [BKey: [Double]] = [:], theirLat: [BKey: [Double]] = [:]
    var openers: [BKey: [Int]] = [:]          // yours, yours ignored, theirs, theirs ignored
    var theirTurn: [BKey: (Int, Int)] = [:]   // their DM texts, their DM turns
    var myTurnDm = (0, 0)
    for k in ranked {
        var runs: [(me: Bool, start: Double, end: Double, n: Int)] = []
        for m in dmTl[k] ?? [] {
            if let last = runs.last, last.me == m.me, m.t - last.end < CONV_GAP {
                runs[runs.count - 1].end = m.t
                runs[runs.count - 1].n += 1
            } else {
                runs.append((m.me, m.t, m.t, 1))
            }
        }
        var nxt = [Int?](repeating: nil, count: runs.count)   // index of the next turn from the other side
        if runs.count >= 2 {
            for i in stride(from: runs.count - 2, through: 0, by: -1) {
                nxt[i] = runs[i + 1].me != runs[i].me ? i + 1 : nxt[i + 1]
            }
        }
        for (i, a) in runs.enumerated() {
            if a.me {
                myTurnDm.0 += a.n
                myTurnDm.1 += 1
            } else {
                let t = theirTurn[k] ?? (0, 0)
                theirTurn[k] = (t.0 + a.n, t.1 + 1)
            }
            let gap: Double? = i > 0 ? a.start - runs[i - 1].end : nil
            if i + 1 < runs.count && (gap == nil || gap! >= QUIET) {
                let b = runs[i + 1]
                if b.me != a.me && b.start - a.end <= REPLY_WINDOW {
                    if b.me { myLat[k, default: []].append(b.start - a.end) } else { theirLat[k, default: []].append(b.start - a.end) }
                }
            }
            if gap == nil || gap! >= CONV_GAP {
                let j = nxt[i]
                if j == nil && endTs - a.end <= REPLY_WINDOW { continue }   // too recent to tell
                var o = openers[k] ?? [0, 0, 0, 0]
                let base = a.me ? 0 : 2
                o[base] += 1
                if j == nil || runs[j!].start - a.end > REPLY_WINDOW { o[base + 1] += 1 }
                openers[k] = o
            }
        }
    }
    let allMine = ranked.flatMap { myLat[$0] ?? [] }
    let yourMedian: Int? = allMine.isEmpty ? nil : pyRound0(median(allMine)!)
    let qual = ranked.filter { (myLat[$0]?.count ?? 0) >= 10 && (theirLat[$0]?.count ?? 0) >= 10 }

    func best(_ lists: [BKey: [Double]], reverse: Bool) -> J {
        let keyed = qual.map { (median(lists[$0] ?? [])!, $0) }
        let pick = reverse
            ? keyed.max { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }!
            : keyed.min { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }!
        return .obj([("person", refs.ref(pick.1)), ("median_sec", .int(pyRound0(pick.0)))])
    }

    func onRead(_ base: Int) -> J {
        let rows = ranked.enumerated().filter { e in
            let o = openers[e.element] ?? [0, 0, 0, 0]
            return o[base] >= 10 && o[base + 1] >= 3
        }.sorted { x, y in
            let a = openers[x.element]!, b = openers[y.element]!
            let ra = Double(a[base + 1]) / Double(a[base]), rb = Double(b[base + 1]) / Double(b[base])
            if ra != rb { return ra > rb }
            if a[base + 1] != b[base + 1] { return a[base + 1] > b[base + 1] }
            return x.offset < y.offset
        }
        return .arr(rows.prefix(3).map { e in
            let o = openers[e.element]!
            return .obj([("person", refs.ref(e.element)), ("ignored", .int(o[base + 1])), ("openers", .int(o[base])),
                         ("pct", .int(pctInt(o[base + 1], o[base])))])
        })
    }

    if qual.count >= 3, let ym = yourMedian {
        let fastestToYou = best(theirLat, reverse: false)
        let youFastestTo = best(myLat, reverse: false)
        let youSlowestTo = best(myLat, reverse: true)
        out["replies"] = section(true, [
            ("your_median_sec", .int(ym)), ("fastest_to_you", fastestToYou), ("you_fastest_to", youFastestTo),
            ("you_slowest_to", youSlowestTo), ("left_you_on_read", onRead(0)), ("you_left_on_read", onRead(2)),
        ])
    } else {
        out["replies"] = section(false)
    }

    // ---- 8. who starts it
    var convTotal = 0, convMine = 0
    var startsBy: [BKey: (Int, Int)] = [:]
    var doubles = Counter<BKey>()
    for k in ranked {
        var prevM: Msg? = nil
        for m in dmTl[k] ?? [] {
            if prevM == nil || m.t - prevM!.t >= CONV_GAP {
                convTotal += 1
                var sb = startsBy[k] ?? (0, 0)
                sb.1 += 1
                if m.me {
                    convMine += 1
                    sb.0 += 1
                }
                startsBy[k] = sb
            }
            if let p = prevM, p.me && m.me && DOUBLE_TEXT_MIN <= m.t - p.t && m.t - p.t < REPLY_WINDOW {
                doubles.add(k)
            }
            prevM = m
        }
    }
    var myTurns = 0, myTurnMsgs = 0
    for (_, tl) in chatTl {
        var prevM: Msg? = nil
        for m in tl {
            var newTurn = true
            if let p = prevM {
                newTurn = m.t - p.t >= CONV_GAP || p.me != m.me || (!m.me && p.person != m.person)
            }
            if m.me {
                myTurnMsgs += 1
                if newTurn { myTurns += 1 }
            }
            prevM = m
        }
    }
    let avgTurn: Num = myTurns > 0 ? .d(pyRound(Double(myTurnMsgs) / Double(myTurns), 1)) : .i(0)
    let doubleTotal = doubles.d.values.reduce(0, +)
    var mostDt: BKey? = nil
    for k in ranked where doubles[k] > 0 && (mostDt == nil || doubles[k] > doubles[mostDt!]) { mostDt = k }
    let yourPct = pctInt(convMine, convTotal)
    let byPerson: [J] = top.map { k in
        let sb = startsBy[k] ?? (0, 0)
        return .obj([("person", refs.ref(k)), ("you_start_pct", .int(pctInt(sb.0, sb.1)))])
    }
    let mostDoubleTexted: J = mostDt.map { .obj([("person", refs.ref($0)), ("count", .int(doubles[$0]))]) } ?? .null
    out["starts"] = section(convTotal >= 30, [
        ("your_pct", .int(yourPct)), ("by_person", .arr(byPerson)), ("double_texts", .int(doubleTotal)),
        ("most_double_texted", mostDoubleTexted), ("avg_msgs_per_turn", avgTurn.json),
    ])

    // ---- 9. tapbacks
    var events: [TapEvent] = []
    for r in try Queries.tapbacks(db, schema, sNs, eNs) {
        guard let typ = r[0].int, let cid = r[4].int else { continue }
        let (isGroup, dm) = chatInfo[cid] ?? (false, nil)
        let reactor: BKey?
        if r[2].truthy {
            reactor = ME_REACTOR
        } else {
            reactor = isGroup ? people.ofHandle(r[3].int) : (dm ?? people.ofHandle(r[3].int))
        }
        let emoji: BKey? = r[1].text.map { BKey($0) }
        events.append(TapEvent(typ: typ, emoji: emoji, reactor: reactor, target: TargetKey(r[5]), targetMine: r[6].isOne))
    }
    let standing = netTapbacks(events)
    let mineTb = standing.filter { $0.reactor == ME_REACTOR }
    let recvTb = standing.filter { $0.reactor != ME_REACTOR && $0.targetMine }
    struct Kind: Hashable {
        let base: Int
        let emoji: BKey?
    }
    var byKind = OrderedDict<Kind, Int>()
    for s in mineTb { byKind.add(Kind(base: s.base, emoji: s.emoji)) }
    var topKind: Kind? = nil
    for k in byKind.keys {
        guard let cur = topKind else { topKind = k; continue }
        let ka = (byKind.get(k), k.base, k.emoji ?? BKey("")), kb = (byKind.get(cur), cur.base, cur.emoji ?? BKey(""))
        if ka.0 > kb.0 || (ka.0 == kb.0 && (ka.1 < kb.1 || (ka.1 == kb.1 && ka.2 < kb.2))) { topKind = k }
    }
    var byType = Counter<Int>()
    for s in mineTb { byType.add(s.base) }
    var fans = Counter<BKey>()
    for s in recvTb where s.base == 0 && people.named(s.reactor) { fans.add(s.reactor!) }
    let fan = fans.d.min { a, b in
        if a.value != b.value { return a.value > b.value }
        let ia = refs.ids[a.key] ?? 999, ib = refs.ids[b.key] ?? 999
        if ia != ib { return ia < ib }
        return a.key < b.key
    }?.key
    var yourTop: J = .null
    if let tk = topKind {
        let emoji: J = TAPBACK_EMOJI[tk.base].map { .str($0) } ?? (tk.emoji.map { .str($0.string) } ?? .null)
        yourTop = .obj([("type", .int(2000 + tk.base)), ("emoji", emoji), ("count", .int(byKind.get(tk)))])
    }
    let biggestFan: J = fan.map { .obj([("person", refs.ref($0)), ("count", .int(fans[$0]))]) } ?? .null
    out["tapbacks"] = section(mineTb.count >= 20, [
        ("sent_total", .int(mineTb.count)), ("received_total", .int(recvTb.count)), ("your_top", yourTop),
        ("by_type_sent", .obj((0...6).map { (String(2000 + $0), .int(byType[$0])) })),
        ("biggest_fan", biggestFan), ("emphasized_sent", .int(byType[4])),
    ])

    // ---- 13. attachments (computed before the type, which needs photo counts)
    var photosS = 0, photosR = 0, videosS = 0, videosR = 0
    var sharers = Counter<BKey>()
    for r in try Queries.attachmentCounts(db, schema, sNs, eNs) {
        let photos = Int(r[2].int ?? 0), videos = Int(r[3].int ?? 0)
        if r[0].truthy {
            photosS += photos
            videosS += videos
        } else {
            photosR += photos
            videosR += videos
            let k = people.ofHandle(r[1].int)
            if people.named(k) { sharers.add(k!, photos + videos) }
        }
    }
    let sharer = sharers.d.min { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }?.key
    let topSharer: J = sharer.map { .obj([("person", refs.ref($0)), ("photos", .int(sharers[$0]))]) } ?? .null
    let attachments = section(photosS + photosR + videosS + videosR >= 10, [
        ("photos_sent", .int(photosS)), ("photos_received", .int(photosR)),
        ("videos_sent", .int(videosS)), ("videos_received", .int(videosR)),
        ("voice_memos_sent", .int(msgs.filter { $0.me && $0.audio }.count)),
        ("voice_memos_received", .int(msgs.filter { !$0.me && $0.audio }.count)),
        ("links_sent", .int(msgs.filter { $0.me && $0.balloon == URL_BALLOON }.count)),
        ("top_sharer", topSharer),
    ])

    // ---- 10. texting type + badges
    out["persona"] = section(true, [
        ("type", .str(textingType(textsFirstPct: convTotal > 0 ? yourPct : nil, replyMedianSec: yourMedian))),
        ("texts_first_pct", .int(yourPct)), ("reply_median_sec", .opt(yourMedian)),
        ("badges", badges(lateNightPct: lateNightPct, groupSharePct: pctInt(myGroupSent, sent),
                          tapbacksSent: mineTb.count, doubleTexts: doubleTotal, avgMsgsPerTurn: avgTurn,
                          photosVideosSent: photosS + videosS, totalSent: sent)),
    ])

    // ---- 11. texting twin: whoever writes most like you
    func ratioSim(_ x: Double, _ y: Double) -> Double {
        let hi = max(x, y), lo = min(x, y)
        return hi == lo ? 1.0 : (lo / hi).squareRoot()
    }
    func mixSim(_ a: [Int], _ b: [Int]) -> Double {
        let ta = a.reduce(0, +), tb = b.reduce(0, +)
        if ta == 0 || tb == 0 { return ta == tb ? 1.0 : 0.0 }
        var d = 0.0
        for i in 0..<a.count { d += abs(Double(a[i]) / Double(ta) - Double(b[i]) / Double(tb)) }
        return 1 - 0.5 * d
    }
    /// (avg length, emoji per text, laughs per text, lowercase share, period share)
    func traits(_ st: Style) -> [Double] {
        let n = Double(st.n)
        return [Double(st.chars) / n, Double(st.emoji) / n, Double(st.laughs.reduce(0, +)) / n,
                st.letter > 0 ? Double(st.lower) / Double(st.letter) : 0.0, Double(st.period) / n]
    }
    func turnAvg(_ t: (Int, Int)) -> Double { t.1 > 0 ? Double(t.0) / Double(t.1) : 0.0 }
    let myTurn = turnAvg(myTurnDm)
    let twinCands = ranked.filter { dmEx[$0] >= 200 && (top.isEmpty || $0 != top[0]) && (styles[$0]?.n ?? 0) >= 100 }
    if withText, let meSt = styles[SELF_KEY], meSt.n >= 100, twinCands.count >= 3 {
        let mt = traits(meSt)
        func similarity(_ k: BKey) -> Double {
            let st = styles[k]!
            let tt = traits(st)
            var sims = [ratioSim(mt[0], tt[0]), ratioSim(mt[1], tt[1]), ratioSim(mt[2], tt[2]),
                        mixSim(meSt.laughs, st.laughs), 1 - abs(mt[3] - tt[3]), 1 - abs(mt[4] - tt[4]),
                        ratioSim(myTurn, turnAvg(theirTurn[k] ?? (0, 0)))]
            if let ym = yourMedian, let tl = theirLat[k], tl.count >= 5 {
                sims.append(ratioSim(Double(ym + 30), median(tl)! + 30))
            }
            return sims.reduce(0, +) / Double(sims.count)
        }
        var bestTwin: (Double, BKey)? = nil
        for k in twinCands {
            let sim = similarity(k)
            if bestTwin == nil || sim > bestTwin!.0 { bestTwin = (sim, k) }   // ties: earliest in ranked
        }
        let (sim, twin) = bestTwin!
        let st = styles[twin]!, tt = traits(st)
        let thTurn = turnAvg(theirTurn[twin] ?? (0, 0))
        let thMed: Double? = (theirLat[twin]?.count ?? 0) >= 5 ? median(theirLat[twin]!) : nil
        var shared: [(String, J)] = []
        if let la = meSt.topLaugh(), la == st.topLaugh() { shared.append(("laugh", .str(LAUGH_NAMES[la]))) }
        if let ea = meSt.topEmoji(), ea == st.topEmoji() { shared.append(("emoji", .str(ea.string))) }
        if mt[3] >= 0.6 && tt[3] >= 0.6 { shared.append(("lowercase", .null)) }
        else if mt[3] <= 0.3 && tt[3] <= 0.3 { shared.append(("capitals", .null)) }
        if myTurn >= 1.8 && thTurn >= 1.8 { shared.append(("bursts", .null)) }
        else if myTurn <= 1.3 && thTurn <= 1.3 { shared.append(("one_text", .null)) }
        if mt[0] <= 25 && tt[0] <= 25 { shared.append(("short", .null)) }
        else if mt[0] >= 60 && tt[0] >= 60 { shared.append(("long", .null)) }
        if let ym = yourMedian, let tm = thMed {
            if ym <= 120 && tm <= 120 { shared.append(("fast", .null)) }
            else if ym >= 1800 && tm >= 1800 { shared.append(("slow", .null)) }
        }
        if mt[4] >= 0.3 && tt[4] >= 0.3 { shared.append(("periods", .null)) }
        out["twin"] = section(true, [
            ("person", refs.ref(twin)), ("match_pct", .int(pyRound0(sim * 100))),
            ("shared", .arr(shared.prefix(3).map { .obj([("id", .str($0.0)), ("value", $0.1)]) })),
        ])
    } else {
        out["twin"] = section(false)
    }

    // ---- 12. time machine
    if prev.count >= 100 {
        let (prevRanked, prevEx, _, _) = rank(prev)
        let prevOrder = prevRanked.filter { prevEx[$0] > 0 }
        var prevIndex: [BKey: Int] = [:]
        for (i, k) in prevOrder.enumerated() where prevIndex[k] == nil { prevIndex[k] = i }
        let now10 = Array(ranked.filter { dmEx[$0] > 0 }.prefix(10))
        let prev10 = Set(prevOrder.prefix(10))
        var climber: (Int, BKey, Int?, Int)? = nil
        for (i0, k) in now10.enumerated() {
            let i = i0 + 1
            let was = prevIndex[k].map { $0 + 1 }
            let climb = (was ?? (prevOrder.count + 1)) - i
            if climb > 0 && (climber == nil || climb > climber!.0) { climber = (climb, k, was, i) }
        }
        var earliestAll: SQLValue? = nil
        for v in try earliestPerChat().values where v != .null {
            if earliestAll == nil || sqlLess(v, earliestAll!) { earliestAll = v }
        }
        var years = 0
        if let ea = earliestAll, let t0 = appleNsToUnix(ea) {
            years = Int(pyFloorDiv(endTs - t0, 365.25 * 86400))
        }
        let newIn = now10.filter { !prev10.contains($0) }.map { refs.ref($0) }
        let biggestClimber: J = climber.map {
            .obj([("person", refs.ref($0.1)), ("from", .opt($0.2)), ("to", .int($0.3))])
        } ?? .null
        out["time_machine"] = section(true, [
            ("new_in_top10", .arr(newIn)), ("biggest_climber", biggestClimber), ("years_of_history", .int(years)),
        ])
    } else {
        out["time_machine"] = section(false)
    }

    out["attachments"] = attachments

    // ---- 14. words (text mode only)
    if withText, let ws = words {
        let topEmoji = ws.topEmoji(), slang = ws.topSlang(), laughs = ws.laughCounts()
        var longestJ: J = .null
        if let (chars, lm) = longest {
            longestJ = .obj([("chars", .int(chars)), ("person", recipient(lm)), ("date", .str(isoDate(days: lm.day)))])
        }
        out["words"] = section(true, [("top_emoji", topEmoji), ("slang", slang), ("laughs", laughs),
                                      ("longest", longestJ)])
    } else {
        out["words"] = section(false)
    }

    let order = ["meta", "intro", "totals", "top_people", "number_one", "groups", "clock", "topography",
                 "replies", "starts", "tapbacks", "persona", "twin", "time_machine", "attachments", "words"]
    var doc = order.map { ($0, out[$0]!) }
    // Contact photos (app only; the CLI and the Python never set `photo`): one small image
    // per person the story shows, keyed by their id, plus "self".
    if let photo = photo {
        var photos: [(String, J)] = []
        if let me = contacts.meKey, let p = photo(me) { photos.append(("self", .str(p))) }
        for n in refs.emitted.keys.sorted() {
            let k = refs.emitted[n]!.string
            guard k.hasPrefix("c:"), let p = photo(String(k.dropFirst(2))) else { continue }
            photos.append(("p_" + pad(n, 2), .str(p)))
        }
        doc.append(("photos", .obj(photos)))
    }
    return .obj(doc)
}

/// Python `<` between two numbers SQLite returned (ints compared exactly).
func sqlLess(_ a: SQLValue, _ b: SQLValue) -> Bool {
    switch (a, b) {
    case (.int(let x), .int(let y)): return x < y
    case (.int(let x), .double(let y)): return Double(x) < y
    case (.double(let x), .int(let y)): return x < Double(y)
    case (.double(let x), .double(let y)): return x < y
    default: return false
    }
}
