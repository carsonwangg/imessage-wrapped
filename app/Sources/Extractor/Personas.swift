// Texting type (2x2) and badges, per METRICS.md section 10 (port of extractor/personas.py).

let FAST_REPLY_SEC = 300      // "fast" = median reply of 5 minutes or less
let TEXTS_FIRST_PCT = 50      // "you text first" = you start at least half

func textingType(textsFirstPct: Int?, replyMedianSec: Int?) -> String {
    let first = textsFirstPct.map { $0 >= TEXTS_FIRST_PCT } ?? false
    let fast = replyMedianSec.map { $0 <= FAST_REPLY_SEC } ?? false
    switch (first, fast) {
    case (true, true): return "typing"
    case (true, false): return "do_not_disturb"
    case (false, true): return "instant_reply"
    case (false, false): return "left_on_read"
    }
}

/// Earned badges, strongest first: [{id, ratio, value}]. ratio 1.0 = just made it.
func badges(lateNightPct: Int, groupSharePct: Int, tapbacksSent: Int, doubleTexts: Int,
            avgMsgsPerTurn: Num, photosVideosSent: Int, totalSent: Int, limit: Int = 3) -> J {
    let sent = Double(max(totalSent, 1))
    let candidates: [(String, Double, Num)] = [
        ("late_night", Double(lateNightPct) / 20, .i(lateNightPct)),
        ("group_chat", Double(groupSharePct) / 45, .i(groupSharePct)),
        ("tapbacks", (Double(tapbacksSent) / sent) / 0.25, .i(tapbacksSent)),
        ("double_texter", (Double(doubleTexts) / sent * 100) / 5, .i(doubleTexts)),
        ("bursts", avgMsgsPerTurn.double / 3, avgMsgsPerTurn),
        ("photos", (Double(photosVideosSent) / sent) / 0.10, .i(photosVideosSent)),
    ]
    // list.sort is stable: equal ratios keep candidate order
    let earned = candidates.enumerated().filter { $0.element.1 >= 1.0 }
        .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
        .map { $0.element }
    return .arr(earned.prefix(limit).map {
        .obj([("id", .str($0.0)), ("ratio", .double(pyRound($0.1, 2))), ("value", $0.2.json)])
    })
}
