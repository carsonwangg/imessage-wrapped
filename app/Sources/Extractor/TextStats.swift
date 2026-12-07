// Opt-in word stats (--with-text), port of extractor/text_stats.py. Text is read in memory
// and reduced to totals; no message text is kept, and no token is reported unless you sent
// it 15+ times. The Python regular expressions are reimplemented as hand-written scanners
// with identical matching rules (Python's \b, \s and re.I differ from ICU's).

let MIN_COUNT = 15   // privacy guard: a token must be sent at least this many times

let STOPWORDS: Set<String> = Set("""
a about above after again all also am an and any are aren't as at be because been before
being below between both but by can can't cannot could couldn't did didn't do does doesn't
doing don't down during each even ever every few for from further get gets getting got had
hadn't has hasn't have haven't having he he'd he'll he's her here here's hers herself him
himself his how how's i i'd i'll i'm i've if in into is isn't it it's its itself just let's
like make me more most much must mustn't my myself need no nor not now of off ok okay on once
one only or other ought our ours ourselves out over own really said same say see she she'd
she'll she's should shouldn't so some still such than that that's the their theirs them
themselves then there there's these they they'd they'll they're they've thing things think
this those though through time to today tomorrow tonight too under until up us very want
was wasn't way we we'd we'll we're we've well were weren't what what's when when's where
where's which while who who's whom why why's will with won't would wouldn't yeah yes yet you
you'd you'll you're you've your yours yourself yourselves im dont cant wont didnt isnt thats
youre ive ill id gonna wanna gotta going know good back day go come came lot right sure
""".split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

/// Drop apostrophes and squeeze runs of one letter to one: "brooo" -> "bro".
func squeeze(_ word: String) -> String {
    var out = Scalars()
    for c in word.unicodeScalars where c != "'" {
        if out.last != c { out.append(c) }
    }
    return makeString(out)
}

/// Slang and texting abbreviations, keyed by their squeezed spelling. Laughs are counted separately.
let SLANG: [String: String] = {
    var d: [String: String] = [:]
    for w in """
    fr frfr ngl tbh tbf idk idc imo imho lowkey highkey istg smh ong deadass bruh bro omg rn wyd
    hbu wbu ily ilysm jk nvm btw ikr tysm ofc sus bet slay vibes sheesh ayo yuh dawg fam bussin
    periodt yessir nah aight ight yk lmk hmu tmrw tmr brb ttyl fyi irl smth fs icl iykyk bffr
    goated wtf wya
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
        d[squeeze(String(w))] = String(w)
    }
    return d
}()
let LAUGH_NAMES = ["lol", "lmao", "haha", "skull", "sob"]

// MARK: - attributedBody

private func find(_ b: [UInt8], _ needle: [UInt8], from: Int = 0, to: Int? = nil) -> Int {
    let end = min(to ?? b.count, b.count)
    if needle.isEmpty || end - from < needle.count { return -1 }
    var i = max(from, 0)
    while i + needle.count <= end {
        if b[i] == needle[0] && Array(b[i..<(i + needle.count)]) == needle { return i }
        i += 1
    }
    return -1
}

private func littleEndian(_ b: [UInt8], _ from: Int, _ count: Int) -> Int {
    var v = 0
    var shift = 0
    var k = from
    while k < min(from + count, b.count) {
        v |= Int(b[k]) << shift
        shift += 8
        k += 1
    }
    return v
}

/// Pull the plain string out of message.attributedBody (an NSAttributedString in NSArchiver
/// typedstream format). Returns nil if it can't be found.
func decodeAttributedBody(_ blob: [UInt8]?) -> String? {
    guard let b = blob, !b.isEmpty else { return nil }
    var i = find(b, Array("NSString".utf8))
    if i < 0 {
        i = find(b, Array("NSMutableString".utf8))
        if i < 0 { return nil }
    }
    let j = find(b, [UInt8(ascii: "+")], from: i, to: i + 32)   // the '+' type tag precedes the length
    if j < 0 { return nil }
    var k = j + 1
    if k >= b.count { return nil }
    var n = Int(b[k])
    k += 1
    if n == 0x81 {
        n = littleEndian(b, k, 2)
        k += 2
    } else if n == 0x82 {
        n = littleEndian(b, k, 4)
        k += 4
    } else if n >= 0x80 {
        return nil
    }
    let lo = min(k, b.count), hi = min(k + n, b.count)
    return String(decoding: b[lo..<max(lo, hi)], as: UTF8.self)
}

func messageText(_ text: SQLValue, _ body: SQLValue) -> String? {
    if text.truthy {
        switch text {
        case .text(let s): return s
        case .blob(let b): return String(decoding: b, as: UTF8.self)
        case .int(let v): return String(v)
        case .double(let v): return pyFloatRepr(v)
        case .null: return nil
        }
    }
    switch body {
    case .blob(let b): return decodeAttributedBody(b)
    case .text(let s): return decodeAttributedBody(Array(s.utf8))
    default: return nil
    }
}

/// clean(): drop U+FFFC (attachment placeholder) and strip.
func cleanText(_ text: String?) -> Scalars {
    pyStrip((text ?? "").scalars.filter { $0.value != 0xFFFC })
}

// MARK: - tokens

private let H: Unicode.Scalar = "h", T: Unicode.Scalar = "t", P: Unicode.Scalar = "p"
private let W: Unicode.Scalar = "w", S: Unicode.Scalar = "s", LONG_S: Unicode.Scalar = "\u{17F}"
private let COLON: Unicode.Scalar = ":", SLASH: Unicode.Scalar = "/", DOT: Unicode.Scalar = "."
private let AT: Unicode.Scalar = "@", APOS: Unicode.Scalar = "'"

/// `https?://\S+` (re.I) at p, within the non-space run ending at e.
private func urlAlt1(_ s: Scalars, _ p: Int, _ e: Int) -> Bool {
    guard p + 4 <= e, s[p] == H, s[p + 1] == T, s[p + 2] == T, s[p + 3] == P else { return false }
    var q = p + 4
    if q < e && (s[q] == S || s[q] == LONG_S) { q += 1 }      // re.I lets 's' match U+017F
    return q + 3 < e && s[q] == COLON && s[q + 1] == SLASH && s[q + 2] == SLASH
}

/// `www\.\S+`
private func urlAlt2(_ s: Scalars, _ p: Int, _ e: Int) -> Bool {
    p + 4 < e && s[p] == W && s[p + 1] == W && s[p + 2] == W && s[p + 3] == DOT
}

/// `\S+@\S+\.\S+` starting at p.
private func urlAlt3(_ s: Scalars, _ p: Int, _ e: Int) -> Bool {
    var a = p + 1
    while a < e && s[a] != AT { a += 1 }
    if a >= e { return false }
    var d = a + 2
    while d <= e - 2 {
        if s[d] == DOT { return true }
        d += 1
    }
    return false
}

/// URL_RE.sub(" ", s). Every alternative ends with a greedy \S+, so a match always runs to
/// the end of its whitespace-delimited run; the third alternative matches at a later start
/// only if it matches at the run start.
func removeURLs(_ s: Scalars) -> Scalars {
    var out = Scalars()
    out.reserveCapacity(s.count)
    var i = 0
    let n = s.count
    while i < n {
        if pyIsSpace(s[i]) {
            out.append(s[i])
            i += 1
            continue
        }
        var e = i
        while e < n && !pyIsSpace(s[e]) { e += 1 }
        var at: Int? = nil
        if urlAlt3(s, i, e) {
            at = i
        } else {
            for p in i..<e where urlAlt1(s, p, e) || urlAlt2(s, p, e) {
                at = p
                break
            }
        }
        if let p = at {
            out.append(contentsOf: s[i..<p])
            out.append(" ")
        } else {
            out.append(contentsOf: s[i..<e])
        }
        i = e
    }
    return out
}

/// tokens(): lower-case, curly apostrophes to straight, URLs out, then
/// WORD_RE = [a-z][a-z']*[a-z]|[a-z], each stripped of "'".
func tokens(_ text: Scalars) -> [String] {
    let low = pyLower(text).map { $0.value == 0x2019 ? APOS : $0 }
    let t = removeURLs(low)
    var out: [String] = []
    var i = 0
    let n = t.count
    while i < n {
        guard isAsciiLower(t[i]) else { i += 1; continue }
        var j = i + 1
        while j < n && (isAsciiLower(t[j]) || t[j] == APOS) { j += 1 }
        var k = j
        while k > i + 1 && t[k - 1] == APOS { k -= 1 }
        out.append(makeString(t[i..<k]))
        i = k
    }
    return out
}

// MARK: - emoji

@inline(__always) private func isRegional(_ c: Unicode.Scalar) -> Bool { (0x1F1E6...0x1F1FF).contains(c.value) }
@inline(__always) private func isEmojiBase2(_ c: Unicode.Scalar) -> Bool {
    (0x1F300...0x1FAFF).contains(c.value) || (0x2600...0x27BF).contains(c.value)
}
@inline(__always) private func isEmojiBase1(_ c: Unicode.Scalar) -> Bool {
    let v = c.value
    return isEmojiBase2(c) || v == 0x203C || v == 0x2049 || v == 0x2B50 || v == 0x2B55 || (0x231A...0x23FF).contains(v)
}
@inline(__always) private func isEmojiMod(_ c: Unicode.Scalar) -> Bool {
    c.value == 0xFE0F || (0x1F3FB...0x1F3FF).contains(c.value)
}

/// EMOJI_RE.findall(text)
func findEmoji(_ s: Scalars) -> [Scalars] {
    var out: [Scalars] = []
    var i = 0
    let n = s.count
    while i < n {
        if isRegional(s[i]) && i + 1 < n && isRegional(s[i + 1]) {
            out.append([s[i], s[i + 1]])
            i += 2
            continue
        }
        if isEmojiBase1(s[i]) {
            var j = i + 1
            while j < n && isEmojiMod(s[j]) { j += 1 }
            while j + 1 < n && s[j].value == 0x200D && isEmojiBase2(s[j + 1]) {
                j += 2
                while j < n && isEmojiMod(s[j]) { j += 1 }
            }
            out.append(Array(s[i..<j]))
            i = j
            continue
        }
        i += 1
    }
    return out
}

// MARK: - laughs

private let L: Unicode.Scalar = "l", O: Unicode.Scalar = "o", M: Unicode.Scalar = "m", A: Unicode.Scalar = "a"

@inline(__always) private func wordBoundaryBefore(_ s: Scalars, _ i: Int) -> Bool { i == 0 || !pyIsWord(s[i - 1]) }
@inline(__always) private func wordBoundaryAt(_ s: Scalars, _ e: Int) -> Bool { e == s.count || !pyIsWord(s[e]) }

/// Count non-overlapping matches of a \b-anchored pattern; `match` returns the end of a match at i.
private func countMatches(_ s: Scalars, _ match: (Scalars, Int) -> Int?) -> Int {
    var n = 0, i = 0
    while i < s.count {
        if let e = match(s, i) {
            n += 1
            i = e
        } else {
            i += 1
        }
    }
    return n
}

/// \blo+l(?:o+l)*\b
private func matchLol(_ s: Scalars, _ i: Int) -> Int? {
    guard s[i] == L, wordBoundaryBefore(s, i) else { return nil }
    var j = i + 1, groups = 0
    while j < s.count && s[j] == O {
        var k = j
        while k < s.count && s[k] == O { k += 1 }
        guard k < s.count && s[k] == L else { break }
        j = k + 1
        groups += 1
    }
    return groups >= 1 && wordBoundaryAt(s, j) ? j : nil
}

/// \blma+o+\b
private func matchLmao(_ s: Scalars, _ i: Int) -> Int? {
    guard s[i] == L, wordBoundaryBefore(s, i), i + 1 < s.count, s[i + 1] == M else { return nil }
    var j = i + 2
    let a0 = j
    while j < s.count && s[j] == A { j += 1 }
    guard j > a0 else { return nil }
    let o0 = j
    while j < s.count && s[j] == O { j += 1 }
    guard j > o0 else { return nil }
    return wordBoundaryAt(s, j) ? j : nil
}

/// \bha(?:ha)+h?\b
private func matchHaha(_ s: Scalars, _ i: Int) -> Int? {
    guard s[i] == H, wordBoundaryBefore(s, i), i + 1 < s.count, s[i + 1] == A else { return nil }
    var j = i + 2, groups = 0
    while j + 1 < s.count && s[j] == H && s[j + 1] == A {
        j += 2
        groups += 1
    }
    guard groups >= 1 else { return nil }
    if j < s.count && s[j] == H { j += 1 }
    return wordBoundaryAt(s, j) ? j : nil
}

// MARK: - WordStats

final class WordStats {
    private var mine: [String: Int] = [:]
    private var theirs: [String: Int] = [:]
    private var myTotal = 0
    private var theirTotal = 0
    private var emoji = Counter<BKey>()
    private var laughs: [String: Int] = ["lol": 0, "lmao": 0, "haha": 0, "skull": 0, "sob": 0]
    private var slang: [String: Int] = [:]
    private let exclude: Set<String>

    init(excludeNames: Set<String>) { exclude = excludeNames }

    func add(_ raw: Scalars, fromMe: Bool) {
        let text = pyStrip(raw.filter { $0.value != 0xFFFC })
        if text.isEmpty { return }
        let words = tokens(text)
        if fromMe {
            for w in words {
                mine[w, default: 0] += 1
                if let sl = SLANG[squeeze(w)] { slang[sl, default: 0] += 1 }
            }
            myTotal += words.count
            for e in findEmoji(text) { emoji.add(BKey(e)) }
            let low = pyLower(text)
            laughs["lol"]! += countMatches(low, matchLol)
            laughs["lmao"]! += countMatches(low, matchLmao)
            laughs["haha"]! += countMatches(low, matchHaha)
            laughs["skull"]! += text.filter { $0.value == 0x1F480 }.count
            laughs["sob"]! += text.filter { $0.value == 0x1F62D }.count
        } else {
            for w in words { theirs[w, default: 0] += 1 }
            theirTotal += words.count
        }
    }

    func topSlang(_ n: Int = 5) -> J {
        let sorted = slang.sorted { x, y in x.value != y.value ? x.value > y.value : pyLess(x.key, y.key) }
        return .arr(sorted.filter { $0.value >= MIN_COUNT }.prefix(n).map {
            .obj([("word", .str($0.key)), ("count", .int($0.value))])
        })
    }

    func topEmoji(_ n: Int = 5) -> J {
        let sorted = emoji.d.sorted { x, y in x.value != y.value ? x.value > y.value : x.key < y.key }
        return .arr(sorted.filter { $0.value >= MIN_COUNT }.prefix(n).map {
            .obj([("emoji", .str($0.key.string)), ("count", .int($0.value))])
        })
    }

    func laughCounts() -> J {
        .obj(["lol", "lmao", "haha", "skull", "sob"].map { ($0, .int(laughs[$0] ?? 0)) })
    }
}

/// [lol, lmao, haha, 💀, 😭] counts in one text.
func laughVector(_ text: Scalars) -> [Int] {
    let low = pyLower(text)
    return [countMatches(low, matchLol), countMatches(low, matchLmao), countMatches(low, matchHaha),
            text.filter { $0.value == 0x1F480 }.count, text.filter { $0.value == 0x1F62D }.count]
}

/// How someone writes, as totals over the texts they sent (for the Texting Twin).
final class Style {
    var n = 0, chars = 0, emoji = 0, lower = 0, letter = 0, period = 0
    var laughs = [0, 0, 0, 0, 0]
    var emojis = Counter<BKey>()

    func add(_ text: Scalars) {
        n += 1
        chars += text.count
        let es = findEmoji(text)
        emoji += es.count
        for e in es { emojis.add(BKey(e)) }
        let lv = laughVector(text)
        for i in 0..<5 { laughs[i] += lv[i] }
        let c = text[0].value
        if c >= 0x61 && c <= 0x7A {
            lower += 1
            letter += 1
        } else if c >= 0x41 && c <= 0x5A {
            letter += 1
        }
        if text.last == DOT && !(text.count >= 2 && text[text.count - 2] == DOT) { period += 1 }
    }

    /// Index into LAUGH_NAMES of the most-used laugh, or nil under 10 laughs.
    func topLaugh() -> Int? {
        if laughs.reduce(0, +) < 10 { return nil }
        var best = 0
        for i in 1..<5 where laughs[i] > laughs[best] { best = i }
        return best
    }

    func topEmoji(_ minimum: Int = 5) -> BKey? {
        let e = emojis.d.min { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
        guard let top = e, top.value >= minimum else { return nil }
        return top.key
    }
}
