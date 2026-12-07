"""Build a fake but internally consistent stats.sample.json that follows METRICS.md.

All people and numbers are invented. Run: python3 -I fixtures/make_sample_stats.py
"""
import json
import math
import random
from datetime import date, datetime, timedelta
from pathlib import Path

rng = random.Random(2026)
YEAR = 2026
START = date(YEAR, 1, 1)
END = date(YEAR, 12, 7)          # run date
DAYS_IN_WINDOW = (END - START).days + 1
GRID_DAYS = 366


def person(i, name, initials, known=True):
    return {"id": f"p_{i:02d}", "name": name, "initials": initials,
            "known": known, "hue": (i * 137) % 360}


P = {
    "maya": person(1, "Maya", "MC"),
    "jordan": person(2, "Jordan", "JP"),
    "mom": person(3, "Mom", "M"),
    "priya": person(4, "Priya", "PS"),
    "leo": person(5, "Leo", "LA"),
    "sam": person(6, "Sam", "SR"),
    "ava": person(7, "Ava", "AK"),
    "unknown": person(8, "(•••) •••-4417", "#", known=False),
    "dev": person(9, "Dev", "DM"),
    "nina": person(10, "Nina", "NO"),
    "theo": person(11, "Theo", "TB"),
    "grace": person(12, "Grace", "GL"),
}

# ---- topography grid: messages per (day, hour) --------------------------------
hour_shape = [0.55, 0.35, 0.2, 0.1, 0.05, 0.03, 0.05, 0.15, 0.35, 0.5, 0.6, 0.7,
              0.8, 0.75, 0.7, 0.75, 0.85, 0.95, 1.0, 0.95, 1.0, 1.1, 1.05, 0.85]
spikes = {date(YEAR, 1, 1): 2.6, date(YEAR, 3, 14): 2.0, date(YEAR, 5, 9): 2.2,
          date(YEAR, 7, 4): 1.8, date(YEAR, 9, 2): 2.4, date(YEAR, 11, 26): 1.9}
grid = [[0] * 24 for _ in range(GRID_DAYS)]
for d in range(DAYS_IN_WINDOW):
    day = START + timedelta(days=d)
    season = 1.0 + 0.25 * math.sin((d / 365) * 2 * math.pi * 2)   # two semesters
    summer = 0.75 if 152 <= d <= 235 else 1.0
    weekend = 1.15 if day.weekday() >= 4 else 1.0
    level = 9.5 * season * summer * weekend * spikes.get(day, 1.0) * rng.uniform(0.7, 1.3)
    for h in range(24):
        grid[d][h] = max(0, round(level * hour_shape[h] * rng.uniform(0.6, 1.4)))

flat = [grid[d][h] for d in range(GRID_DAYS) for h in range(24)]
total = sum(flat)
hours = [sum(grid[d][h] for d in range(GRID_DAYS)) for h in range(24)]
week_hour = [[0] * 24 for _ in range(7)]
for d in range(DAYS_IN_WINDOW):
    wd = (START + timedelta(days=d)).weekday()
    for h in range(24):
        week_hour[wd][h] += grid[d][h]
day_totals = [sum(grid[d]) for d in range(DAYS_IN_WINDOW)]
busiest_idx = max(range(DAYS_IN_WINDOW), key=lambda i: day_totals[i])
peak_hour = max(range(24), key=lambda h: hours[h])

sent = round(total * 0.46)
received = total - sent
prev_total = round(total / 1.18)
late_night_sent_pct = 24

# ---- people ---------------------------------------------------------------------
dm_total = round(total * 0.58)
top = [("maya", 0.231, 0.51, 23), ("jordan", 0.142, 0.47, 22), ("mom", 0.088, 0.42, 19),
       ("priya", 0.071, 0.53, 0), ("leo", 0.058, 0.45, 21)]
top_people = []
for rank, (key, share, sent_ratio, top_hour) in enumerate(top, 1):
    ex = round(dm_total * share)
    s = round(ex * sent_ratio)
    top_people.append({"rank": rank, "person": P[key], "exchanged": ex, "sent": s,
                       "received": ex - s, "share_pct": round(share * 100, 1),
                       "top_hour": top_hour})

dm_sent = round(sent * 0.55)
group_sent = sent - dm_sent
group_share_of_sent = round(group_sent / sent * 100)

your_median_sec = 252
avg_msgs_per_turn = 2.4
tap_sent = round(sent * 0.17)

starts_pct = 57
double_texts = 1186
photos_videos_sent = 2311 + 402
texts_first = starts_pct >= 50
replies_fast = your_median_sec <= 300
TYPES = {(True, True): "typing", (True, False): "do_not_disturb",
         (False, True): "instant_reply", (False, False): "left_on_read"}
persona_type = TYPES[(texts_first, replies_fast)]

group_your_rank = 4
# id -> (ratio vs. the line, value for the "Shown as" copy)
badge_ratios = {
    "late_night": (late_night_sent_pct / 20, late_night_sent_pct),
    "group_chat": (group_share_of_sent / 45, group_share_of_sent),
    "tapbacks": ((tap_sent / sent) / 0.25, tap_sent),
    "double_texter": ((double_texts / sent * 100) / 5, double_texts),
    "bursts": (avg_msgs_per_turn / 3, avg_msgs_per_turn),
    "photos": ((photos_videos_sent / sent) / 0.10, photos_videos_sent),
}
badges = sorted(([k, r, v] for k, (r, v) in badge_ratios.items() if r >= 1.0),
                key=lambda b: -b[1])[:3]
badges = [{"id": k, "ratio": round(r, 2), "value": v} for k, r, v in badges]


def label_for(h):
    if 5 <= h <= 9:
        return "early_bird"
    if 10 <= h <= 16:
        return "nine_to_five"
    if 17 <= h <= 21:
        return "evening"
    return "night_owl"


may9 = (date(YEAR, 5, 9) - START).days
maya_biggest = round(day_totals[may9] * 0.62)   # her share of that day's traffic
stats = {
    "meta": {
        "schema": 1, "year": YEAR,
        "window_start": f"{START.isoformat()}T00:00:00-05:00",
        "window_end": f"{END.isoformat()}T21:14:00-05:00",
        "timezone": "America/New_York", "text_mode": True,
        "owner_name": "Alex", "earliest_in_window": f"{START.isoformat()}T00:00:41-05:00",
        "sample": True,
    },
    "intro": {"available": True, "first_sent": {
        "person": P["maya"], "at": f"{START.isoformat()}T00:00:41-05:00",
        "is_group": False, "text": "HAPPY NEW YEAR 🎉🎉 where did you go"}},
    "totals": {
        "available": True, "sent": sent, "received": received, "total": total,
        "prev_total": prev_total, "change_pct": round((total - prev_total) / prev_total * 100),
        "per_day": round(total / DAYS_IN_WINDOW, 1), "people": 143,
        "busiest_day": {"date": (START + timedelta(days=busiest_idx)).isoformat(),
                        "count": day_totals[busiest_idx], "top_chat": "the boys 🏀"}},
    "top_people": {"available": True, "items": top_people},
    "number_one": {
        "available": True, "person": P["maya"], "share_of_sent_pct": 26.4,
        "streak": {"days": 87, "start": "2026-08-30", "end": "2026-11-24"},
        "late_night_pct": 33, "biggest_day": {"date": "2026-05-09", "count": maya_biggest},
        "texting_since": 2019},
    "groups": {
        "available": True, "count_active": 14,
        "top": {"name": "the boys 🏀", "messages": 9214, "members": 7, "your_rank": group_your_rank,
                "your_share_pct": 15.1, "loudest": P["jordan"],
                "leaderboard": [{"rank": 1, "person": P["jordan"], "messages": 2764, "pct": 30.0},
                                {"rank": 2, "person": P["leo"], "messages": 2120, "pct": 23.0},
                                {"rank": 3, "person": P["dev"], "messages": 1659, "pct": 18.0},
                                {"rank": 4, "person": "self", "messages": 1391, "pct": 15.1}]},
        "ranked": [
            {"name": "the boys 🏀", "messages": 9214, "members": 7, "your_share_pct": 15.1},
            {"name": "Fam ❤️", "messages": 6120, "members": 5, "your_share_pct": 18.4},
            {"name": "Roommates 🏠", "messages": 4387, "members": 4, "your_share_pct": 31.0},
            {"name": "Lake trip planning", "messages": 2051, "members": 9, "your_share_pct": 9.6},
            {"name": "You, Ava, Sam +2", "messages": 1318, "members": 5, "your_share_pct": 26.3}],
        "group_share_of_sent_pct": group_share_of_sent},
    "clock": {
        "available": True, "hours": hours, "peak_hour": peak_hour,
        "late_night_pct": late_night_sent_pct, "label": label_for(peak_hour),
        "week_hour": week_hour},
    "topography": {"available": True, "days": GRID_DAYS, "hours": 24, "grid": flat},
    "replies": {
        "available": True, "your_median_sec": your_median_sec,
        "fastest_to_you": {"person": P["mom"], "median_sec": 38},
        "you_fastest_to": {"person": P["maya"], "median_sec": 41},
        "you_slowest_to": {"person": P["sam"], "median_sec": 15840},
        "left_you_on_read": [{"person": P["jordan"], "ignored": 14, "openers": 31, "pct": 45},
                             {"person": P["ava"], "ignored": 9, "openers": 27, "pct": 33},
                             {"person": P["leo"], "ignored": 5, "openers": 22, "pct": 23}],
        "you_left_on_read": [{"person": P["sam"], "ignored": 11, "openers": 19, "pct": 58},
                             {"person": P["grace"], "ignored": 6, "openers": 14, "pct": 43},
                             {"person": P["priya"], "ignored": 4, "openers": 25, "pct": 16}]},
    "starts": {
        "available": True, "your_pct": starts_pct, "avg_msgs_per_turn": avg_msgs_per_turn,
        "by_person": [{"person": P[k], "you_start_pct": v} for k, v in
                      [("maya", 49), ("jordan", 38), ("mom", 22), ("priya", 71), ("leo", 64)]],
        "double_texts": double_texts, "most_double_texted": {"person": P["priya"], "count": 214}},
    "tapbacks": {
        "available": True, "sent_total": tap_sent, "received_total": round(tap_sent * 1.3),
        "your_top": {"type": 2003, "emoji": "😂", "count": round(tap_sent * 0.41)},
        "by_type_sent": {"2000": round(tap_sent * 0.27), "2001": round(tap_sent * 0.14),
                         "2002": round(tap_sent * 0.01), "2003": round(tap_sent * 0.41),
                         "2004": round(tap_sent * 0.12), "2005": round(tap_sent * 0.02),
                         "2006": round(tap_sent * 0.03)},
        "biggest_fan": {"person": P["ava"], "count": 388},
        "emphasized_sent": round(tap_sent * 0.12)},
    "persona": {
        "available": True, "type": persona_type,
        "texts_first_pct": starts_pct, "reply_median_sec": your_median_sec,
        "badges": badges},
    "twin": {"available": True, "person": P["priya"], "match_pct": 87,
             "shared": [{"id": "laugh", "value": "lmao"}, {"id": "lowercase", "value": None},
                        {"id": "bursts", "value": None}]},
    "time_machine": {
        "available": True,
        "new_in_top10": [P["priya"], P["ava"]],
        "biggest_climber": {"person": P["priya"], "from": None, "to": 4},
        "years_of_history": 8},
    "attachments": {
        "available": True, "photos_sent": 2311, "photos_received": 3874,
        "videos_sent": 402, "videos_received": 655, "voice_memos_sent": 58,
        "voice_memos_received": 131, "links_sent": 947,
        "top_sharer": {"person": P["grace"], "photos": 861}},
    "words": {
        "available": True,
        "top_emoji": [{"emoji": "😭", "count": 3120}, {"emoji": "💀", "count": 1877},
                      {"emoji": "🙏", "count": 904}, {"emoji": "🫡", "count": 611},
                      {"emoji": "❤️", "count": 540}],
        "slang": [{"word": "lowkey", "count": 1204}, {"word": "fr", "count": 866},
                  {"word": "ngl", "count": 412}, {"word": "bro", "count": 301}, {"word": "istg", "count": 97}],
        "laughs": {"lol": 2210, "lmao": 1489, "haha": 377, "skull": 1877, "sob": 3120},
        "longest": {"chars": 1836, "person": P["jordan"], "date": "2026-04-18"}},
}

out = Path(__file__).resolve().parent.parent / "stats.sample.json"
out.write_text(json.dumps(stats, ensure_ascii=False, indent=1) + "\n")
print(f"wrote {out.name}: total={total} sent={sent} peak_hour={peak_hour} "
      f"persona={stats['persona']}")
