"""Texting type (2x2) and badges, per METRICS.md section 10."""

FAST_REPLY_SEC = 300      # "fast" = median reply of 5 minutes or less
TEXTS_FIRST_PCT = 50      # "you text first" = you start at least half

TYPES = {
    (True, True): "typing",
    (True, False): "do_not_disturb",
    (False, True): "instant_reply",
    (False, False): "left_on_read",
}


def texting_type(texts_first_pct, reply_median_sec):
    first = texts_first_pct is not None and texts_first_pct >= TEXTS_FIRST_PCT
    fast = reply_median_sec is not None and reply_median_sec <= FAST_REPLY_SEC
    return TYPES[(first, fast)]


def badges(*, late_night_pct, group_share_pct, tapbacks_sent, double_texts,
           avg_msgs_per_turn, photos_videos_sent, total_sent, limit=3):
    """Earned badges, strongest first: [{id, ratio, value}]. ratio 1.0 = just made it."""
    sent = max(total_sent, 1)
    candidates = [
        ("late_night", (late_night_pct or 0) / 20, late_night_pct or 0),
        ("group_chat", (group_share_pct or 0) / 45, group_share_pct or 0),
        ("tapbacks", (tapbacks_sent / sent) / 0.25, tapbacks_sent),
        ("double_texter", (double_texts / sent * 100) / 5, double_texts),
        ("bursts", (avg_msgs_per_turn or 0) / 3, avg_msgs_per_turn or 0),
        ("photos", (photos_videos_sent / sent) / 0.10, photos_videos_sent),
    ]
    earned = [c for c in candidates if c[1] >= 1.0]
    earned.sort(key=lambda c: -c[1])
    return [{"id": k, "ratio": round(r, 2), "value": v} for k, r, v in earned[:limit]]
