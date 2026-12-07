"""Compute every stats.json section from chat.db + AddressBook, per METRICS.md."""
import math
import re
import statistics
from collections import Counter, defaultdict
from datetime import datetime

import personas
import queries
import text_stats
from contacts import is_short_code, normalize_handle

CONV_GAP = 4 * 3600          # a new conversation starts after 4h of silence
REPLY_WINDOW = 24 * 3600     # a reply has to come within 24h
DOUBLE_TEXT_MIN = 30 * 60    # a double text is a new message of yours 30+ min after your last
QUIET = 30 * 60              # reply times only count texts that came after 30+ min of quiet
MIN_PERSON = 50              # per-person stats need 50+ messages exchanged
URL_BALLOON = "com.apple.messages.URLBalloonProvider"
TAPBACK_EMOJI = {0: "❤️", 1: "👍", 2: "👎", 3: "😂", 4: "‼️", 5: "❓"}


# ------------------------------------------------------------------------ helpers

class Msg:
    __slots__ = ("rowid", "t", "me", "person", "chat", "group", "audio", "balloon", "local")

    def __init__(self, rowid, t, me, person, chat, group, audio, balloon, local):
        self.rowid, self.t, self.me, self.person = rowid, t, me, person
        self.chat, self.group, self.audio, self.balloon, self.local = chat, group, audio, balloon, local


def section(available, **fields):
    return dict(available=True, **fields) if available else {"available": False}


def shift_year(dt, years=-1):
    try:
        return dt.replace(year=dt.year + years)
    except ValueError:                       # Feb 29
        return dt.replace(year=dt.year + years, day=28)


def mask(handle_id):
    if "@" in (handle_id or ""):
        return "Unknown email"
    digits = re.sub(r"\D", "", handle_id or "")
    return "(•••) •••-%s" % digits[-4:] if len(digits) >= 4 else "Unknown"


def median(xs):
    return statistics.median(xs) if xs else None


def pct(part, whole, digits=0):
    if not whole:
        return 0
    v = part / whole * 100
    return round(v) if digits == 0 else round(v, digits)


def longest_run(sorted_dates):
    best = (0, None, None)
    run_start = prev = None
    n = 0
    for d in sorted_dates:
        if prev is not None and (d - prev).days == 1:
            n += 1
        else:
            n, run_start = 1, d
        if n > best[0]:
            best = (n, run_start, d)
        prev = d
    return best


def clock_label(h):
    if 5 <= h <= 9:
        return "early_bird"
    if 10 <= h <= 16:
        return "nine_to_five"
    if 17 <= h <= 21:
        return "evening"
    return "night_owl"


def net_tapbacks(events):
    """events: (type, emoji, reactor, target, target_is_mine) in time order.
    Removals (3000+) cancel additions of the same type, reactor and target. Each
    (type, emoji, reactor, target) counts at most once.
    Returns [(base, emoji, reactor, target_is_mine)] for the tapbacks that stand."""
    net = {}
    for typ, emoji, reactor, target, target_mine in events:
        base = typ % 1000
        if base > 6:
            continue
        key = (base, emoji if base == 6 else None, reactor, target)
        rec = net.setdefault(key, [0, target_mine])
        rec[0] = max(0, min(1, rec[0] + (-1 if typ >= 3000 else 1)))
    return [(k[0], k[1], k[2], v[1]) for k, v in net.items() if v[0] > 0]


# ------------------------------------------------------------------------- people

class People:
    def __init__(self, handles, contacts):
        self.contacts = contacts
        self.info = {}
        self.of_handle_id = {}
        for rowid, hid in handles.items():
            self.of_handle_id[rowid] = self._key(hid)

    def _key(self, hid):
        if self.contacts.is_me(hid):
            return "self"
        c = self.contacts.lookup(hid)
        if c is not None:
            key = "c:" + c
            if key not in self.info:
                rec = self.contacts.records[c]
                first = rec["first"] or rec["nick"] or rec["last"] or rec["org"] or "Contact"
                self.info[key] = dict(first=first, last=rec["last"] if rec["first"] else "",
                                      known=True, short=False)
            return key
        key = "h:" + normalize_handle(hid)
        if key not in self.info:
            self.info[key] = dict(first=mask(hid), last="", known=False, short=is_short_code(hid))
        return key

    def of_handle(self, rowid):
        return self.of_handle_id.get(rowid)

    def eligible(self, key):
        return bool(key) and key != "self" and key in self.info and not self.info[key]["short"]

    def named(self, key):
        """Eligible and in your contacts: the only people the story names."""
        return self.eligible(key) and self.info[key]["known"]


class Refs:
    """Person refs: {id, name, initials, known, hue}. ids are indexes, not hashes."""

    def __init__(self, people, order):
        self.people = people
        self.ids = {}
        firsts = Counter(people.info[k]["first"] for k in order if people.info[k]["known"])
        self.dup_first = {f for f, n in firsts.items() if n > 1}
        for k in order:
            self._id(k)

    def _id(self, key):
        if key not in self.ids:
            self.ids[key] = len(self.ids) + 1
        return self.ids[key]

    def name(self, key):
        if key == "self":
            return "You"
        i = self.people.info[key]
        if i["known"] and i["first"] in self.dup_first and i["last"]:
            return "%s %s." % (i["first"], i["last"][0].upper())
        return i["first"]

    def ref(self, key):
        if key == "self":
            return "self"
        n = self._id(key)
        i = self.people.info[key]
        if i["known"]:
            initials = (i["first"][:1] + i["last"][:1]).upper()
        else:
            initials = "#"
        return {"id": "p_%02d" % n, "name": self.name(key), "initials": initials,
                "known": i["known"], "hue": (n * 137) % 360}


# ------------------------------------------------------------------------ compute

def compute(conn, contacts, *, year, now, tz, tz_name, with_text):
    schema = queries.Schema(conn)
    start = datetime(year, 1, 1, tzinfo=tz)
    end = min(now, datetime(year + 1, 1, 1, tzinfo=tz))
    p_start, p_end = shift_year(start), shift_year(end)
    s_ns, e_ns = queries.unix_to_apple_ns(start.timestamp()), queries.unix_to_apple_ns(end.timestamp())
    ps_ns, pe_ns = queries.unix_to_apple_ns(p_start.timestamp()), queries.unix_to_apple_ns(p_end.timestamp())
    end_ts = end.timestamp()

    _earliest = {}

    def earliest_per_chat():          # one all-time scan, only if needed
        if not _earliest:
            _earliest.update(queries.earliest_per_chat(conn, schema))
        return _earliest

    handles = queries.handles(conn)
    chats = queries.chats(conn)
    members = queries.chat_members(conn)
    people = People(handles, contacts)

    chat_info = {}
    for cid, (style, _name, _ident) in chats.items():
        is_group = style == 43
        dm = None
        if not is_group and members.get(cid):
            dm = people.of_handle(members[cid][0])
        chat_info[cid] = (is_group, dm)

    def load(rows):
        out = []
        for rowid, d, me, hid, cid, audio, balloon in rows:
            is_group, dm = chat_info.get(cid, (False, None))
            if is_group:
                person = None if me else people.of_handle(hid)
            else:
                person = dm or people.of_handle(hid)
            t = queries.apple_ns_to_unix(d)
            out.append(Msg(rowid, t, bool(me), person, cid, is_group, audio, balloon,
                           datetime.fromtimestamp(t, tz)))
        return out

    msgs = load(queries.messages(conn, schema, s_ns, e_ns))
    prev = load(queries.messages(conn, schema, ps_ns, pe_ns))
    by_rowid = {m.rowid: m for m in msgs}

    def rank(window):
        sent_to, dm_ex, dm_sent = Counter(), Counter(), Counter()
        for m in window:
            if m.group:
                if m.me:
                    for h in members.get(m.chat, []):
                        sent_to[people.of_handle(h)] += 1
            elif m.person:
                dm_ex[m.person] += 1
                if m.me:
                    dm_sent[m.person] += 1
                    sent_to[m.person] += 1
        keys = [k for k in set(dm_ex) | set(sent_to) if people.eligible(k) and sent_to[k] > 0]
        everyone = len(keys)
        keys = [k for k in keys if people.info[k]["known"]]
        keys.sort(key=lambda k: (-dm_ex[k], people.info[k]["first"], k))
        return keys, dm_ex, dm_sent, everyone

    ranked, dm_ex, dm_sent, people_count = rank(msgs)
    ranked_set = set(ranked)
    refs = Refs(people, ranked)

    def group_name(cid):
        _style, name, _ident = chats[cid]
        if name.strip():
            return name.strip()
        others = [k for k in (people.of_handle(h) for h in members.get(cid, [])) if k and k != "self"]
        names = [refs.name(k) for k in others if people.named(k)]
        shown = ["You"] + names[:2]
        extra = len(others) - len(shown) + 1
        return ", ".join(shown) + (" +%d" % extra if extra > 0 else "")

    def chat_name(cid):
        is_group, dm = chat_info.get(cid, (False, None))
        if is_group:
            return group_name(cid)
        return refs.name(dm) if dm and dm != "self" else ("You" if dm == "self" else "Unknown")

    def recipient(m):
        """Person ref for a DM, or the group's name for a group."""
        if m.group:
            return group_name(m.chat)
        return refs.ref(m.person) if m.person else "Unknown"

    # per-person DM timelines and per-chat timelines
    dm_tl, chat_tl = defaultdict(list), defaultdict(list)
    for m in msgs:
        chat_tl[m.chat].append(m)
        if not m.group and m.person:
            dm_tl[m.person].append(m)

    sent = sum(1 for m in msgs if m.me)
    received = len(msgs) - sent
    total = len(msgs)
    out = {}

    # ---- meta
    out["meta"] = {
        "schema": 1, "year": year,
        "window_start": start.isoformat(timespec="seconds"),
        "window_end": end.isoformat(timespec="seconds"),
        "timezone": tz_name, "text_mode": bool(with_text),
        "owner_name": contacts.owner_first_name(),
        "earliest_in_window": msgs[0].local.isoformat(timespec="seconds") if msgs else None,
    }

    # ---- text mode: read text once, in memory; keep only totals
    first_sent = next((m for m in msgs if m.me), None)
    first_text = None
    words = longest = None
    styles = defaultdict(text_stats.Style)
    if with_text:
        words = text_stats.WordStats(contacts.all_name_tokens())
        for rowid, me, text, body in queries.texts(conn, schema, s_ns, e_ns):
            m = by_rowid.get(rowid)
            if m is None:
                continue
            s = text_stats.clean(text_stats.message_text(text, body))
            words.add(s, bool(me))
            who = "self" if me else m.person
            if s and who:
                styles[who].add(s)
            if me:
                if first_sent is not None and rowid == first_sent.rowid:
                    first_text = s
                if s and (longest is None or len(s) > longest[0]):
                    longest = (len(s), m)

    # ---- 1. intro
    if first_sent:
        fs = {"person": recipient(first_sent),
              "at": first_sent.local.isoformat(timespec="seconds"),
              "is_group": first_sent.group}
        if with_text:
            fs["text"] = (first_text or "")[:80]
        out["intro"] = section(True, first_sent=fs)
    else:
        out["intro"] = section(False)

    # ---- 2. totals
    days = (end.date() - start.date()).days + 1
    day_totals = Counter(m.local.date() for m in msgs)
    busiest = max(day_totals.items(), key=lambda kv: (kv[1], -kv[0].toordinal())) if day_totals else None
    busiest_chat = None
    if busiest:
        per_chat = Counter(m.chat for m in msgs if m.local.date() == busiest[0])
        busiest_chat = chat_name(per_chat.most_common(1)[0][0])
    out["totals"] = section(
        total >= 100, sent=sent, received=received, total=total, prev_total=len(prev),
        change_pct=round((total - len(prev)) / len(prev) * 100) if prev else None,
        per_day=round(total / max(days, 1), 1), people=people_count,
        busiest_day={"date": busiest[0].isoformat(), "count": busiest[1], "top_chat": busiest_chat}
        if busiest else None)

    # ---- 3. top 5
    all_ranked_dm = sum(dm_ex[k] for k in ranked)
    top = [k for k in ranked if dm_ex[k] >= MIN_PERSON][:5]
    items = []
    for i, k in enumerate(top, 1):
        hours = Counter(m.local.hour for m in dm_tl[k])
        items.append({"rank": i, "person": refs.ref(k), "exchanged": dm_ex[k], "sent": dm_sent[k],
                      "received": dm_ex[k] - dm_sent[k], "share_pct": pct(dm_ex[k], all_ranked_dm, 1),
                      "top_hour": min(hours, key=lambda h: (-hours[h], h))})
    out["top_people"] = section(len(items) >= 3, items=items)

    # ---- 4. number one
    if len(items) >= 3:
        k = top[0]
        tl = dm_tl[k]
        my_dm_sent = sum(1 for m in msgs if m.me and not m.group)
        both = sorted({m.local.date() for m in tl if m.me} & {m.local.date() for m in tl if not m.me})
        n, s, e = longest_run(both)
        their_days = Counter(m.local.date() for m in tl)
        bd = max(their_days.items(), key=lambda kv: (kv[1], -kv[0].toordinal()))
        earliest = earliest_per_chat()
        first_ever = min((earliest[c] for c, (g, dm) in chat_info.items()
                          if not g and dm == k and c in earliest), default=None)
        out["number_one"] = section(
            True, person=refs.ref(k), share_of_sent_pct=pct(dm_sent[k], my_dm_sent, 1),
            streak={"days": n, "start": s.isoformat() if s else None, "end": e.isoformat() if e else None},
            late_night_pct=pct(sum(1 for m in tl if m.local.hour < 5), len(tl)),
            biggest_day={"date": bd[0].isoformat(), "count": bd[1]},
            texting_since=datetime.fromtimestamp(queries.apple_ns_to_unix(first_ever), tz).year
            if first_ever is not None else None)
    else:
        out["number_one"] = section(False)

    # ---- 5. groups
    my_group_sent = sum(1 for m in msgs if m.me and m.group)
    active = {c: tl for c, tl in chat_tl.items() if chat_info[c][0] and len(tl) >= 10}
    if active:
        cid = max(active, key=lambda c: (len(active[c]), -c))
        tl = active[cid]
        counts = Counter("self" if m.me else m.person for m in tl if m.me or m.person)
        for h in members.get(cid, []):
            counts.setdefault(people.of_handle(h), 0)
        mine = counts.get("self", 0)
        loudest = max((k for k in counts if k == "self" or people.named(k)),
                      key=lambda k: (counts[k], k == "self"))
        # who talks the most: the top 3, plus you if you're not in it
        board = sorted((k for k in counts if k is not None), key=lambda k: (-counts[k], k != "self", k))
        rows = [(i, k) for i, k in enumerate(board) if i < 3 or k == "self"]
        leaderboard = [{"rank": i + 1, "person": refs.ref(k) if k == "self" or people.named(k) else None,
                        "messages": counts[k], "pct": pct(counts[k], len(tl), 1)} for i, k in rows]
        out["groups"] = section(
            True, count_active=len(active),
            top={"name": group_name(cid), "messages": len(tl), "members": len(members.get(cid, [])) + 1,
                 "your_rank": 1 + sum(1 for k, v in counts.items() if k != "self" and v > mine),
                 "your_share_pct": pct(mine, len(tl), 1), "loudest": refs.ref(loudest),
                 "leaderboard": leaderboard},
            ranked=[{"name": group_name(c), "messages": len(active[c]), "members": len(members.get(c, [])) + 1,
                     "your_share_pct": pct(sum(1 for m in active[c] if m.me), len(active[c]), 1)}
                    for c in sorted(active, key=lambda c: (-len(active[c]), c))[:5]],
            group_share_of_sent_pct=pct(my_group_sent, sent))
    else:
        out["groups"] = section(False)

    # ---- 6. clock + topography
    hours = [0] * 24
    week_hour = [[0] * 24 for _ in range(7)]
    grid = [0] * (366 * 24)
    late_sent = 0
    for m in msgs:
        h = m.local.hour
        hours[h] += 1
        week_hour[m.local.weekday()][h] += 1
        grid[(m.local.date() - start.date()).days * 24 + h] += 1
        if m.me and h < 5:
            late_sent += 1
    peak = min(range(24), key=lambda h: (-hours[h], h))
    late_night_pct = pct(late_sent, sent)
    out["clock"] = section(total >= 100, hours=hours, peak_hour=peak, late_night_pct=late_night_pct,
                           label=clock_label(peak), week_hour=week_hour)
    out["topography"] = section(total >= 100, days=366, hours=24, grid=grid)

    # ---- 7. replies
    # A turn is a run of texts from one side with no 4-hour gap. Reply times only count
    # answers to a turn that came after 30+ minutes of quiet, so fast back-and-forth doesn't
    # set the number. An opener is a turn that starts a conversation; it's ignored when the
    # other side doesn't answer within a day.
    my_lat, their_lat = defaultdict(list), defaultdict(list)
    openers = defaultdict(lambda: [0, 0, 0, 0])   # yours, yours ignored, theirs, theirs ignored
    their_turn = defaultdict(lambda: [0, 0])      # their DM texts, their DM turns
    my_turn_dm = [0, 0]
    for k in ranked:
        runs = []
        for m in dm_tl[k]:
            if runs and runs[-1][0] == m.me and m.t - runs[-1][2] < CONV_GAP:
                runs[-1][2] = m.t
                runs[-1][3] += 1
            else:
                runs.append([m.me, m.t, m.t, 1])
        nxt = [None] * len(runs)                  # index of the next turn from the other side
        for i in range(len(runs) - 2, -1, -1):
            nxt[i] = i + 1 if runs[i + 1][0] != runs[i][0] else nxt[i + 1]
        for i, a in enumerate(runs):
            tally = my_turn_dm if a[0] else their_turn[k]
            tally[0] += a[3]
            tally[1] += 1
            gap = a[1] - runs[i - 1][2] if i else None
            if i + 1 < len(runs) and (gap is None or gap >= QUIET):
                b = runs[i + 1]
                if b[0] != a[0] and b[1] - a[2] <= REPLY_WINDOW:
                    (my_lat if b[0] else their_lat)[k].append(b[1] - a[2])
            if gap is None or gap >= CONV_GAP:
                j = nxt[i]
                if j is None and end_ts - a[2] <= REPLY_WINDOW:
                    continue                      # too recent to tell
                o = openers[k]
                base = 0 if a[0] else 2
                o[base] += 1
                if j is None or runs[j][1] - a[2] > REPLY_WINDOW:
                    o[base + 1] += 1
    all_mine = [x for k in ranked for x in my_lat[k]]
    your_median = round(median(all_mine)) if all_mine else None
    qual = [k for k in ranked if len(my_lat[k]) >= 10 and len(their_lat[k]) >= 10]

    def best(key_fn, lst, reverse=False):
        k = (max if reverse else min)(qual, key=lambda q: (key_fn(q), q))
        return {"person": refs.ref(k), "median_sec": round(key_fn(k))}

    def on_read(base):
        rows = [k for k in ranked if openers[k][base] >= 10 and openers[k][base + 1] >= 3]
        rows.sort(key=lambda k: (-openers[k][base + 1] / openers[k][base], -openers[k][base + 1],
                                 ranked.index(k)))
        return [{"person": refs.ref(k), "ignored": openers[k][base + 1], "openers": openers[k][base],
                 "pct": pct(openers[k][base + 1], openers[k][base])} for k in rows[:3]]

    if len(qual) >= 3 and your_median is not None:
        out["replies"] = section(
            True, your_median_sec=your_median,
            fastest_to_you=best(lambda q: median(their_lat[q]), their_lat),
            you_fastest_to=best(lambda q: median(my_lat[q]), my_lat),
            you_slowest_to=best(lambda q: median(my_lat[q]), my_lat, reverse=True),
            left_you_on_read=on_read(0), you_left_on_read=on_read(2))
    else:
        out["replies"] = section(False)

    # ---- 8. who starts it
    conv_total = conv_mine = 0
    starts_by = defaultdict(lambda: [0, 0])
    doubles = Counter()
    for k in ranked:
        prev_m = None
        for m in dm_tl[k]:
            if prev_m is None or m.t - prev_m.t >= CONV_GAP:
                conv_total += 1
                starts_by[k][1] += 1
                if m.me:
                    conv_mine += 1
                    starts_by[k][0] += 1
            if prev_m is not None and prev_m.me and m.me and DOUBLE_TEXT_MIN <= m.t - prev_m.t < REPLY_WINDOW:
                doubles[k] += 1
            prev_m = m
    my_turns = my_turn_msgs = 0
    for cid, tl in chat_tl.items():
        prev_m = None
        for m in tl:
            new_turn = (prev_m is None or m.t - prev_m.t >= CONV_GAP or prev_m.me != m.me
                        or (not m.me and prev_m.person != m.person))
            if m.me:
                my_turn_msgs += 1
                if new_turn:
                    my_turns += 1
            prev_m = m
    avg_turn = round(my_turn_msgs / my_turns, 1) if my_turns else 0
    double_total = sum(doubles.values())
    most_dt = max(doubles, key=lambda k: (doubles[k], -ranked.index(k))) if doubles else None
    your_pct = pct(conv_mine, conv_total)
    out["starts"] = section(
        conv_total >= 30, your_pct=your_pct,
        by_person=[{"person": refs.ref(k), "you_start_pct": pct(*starts_by[k])} for k in top],
        double_texts=double_total,
        most_double_texted={"person": refs.ref(most_dt), "count": doubles[most_dt]} if most_dt else None,
        avg_msgs_per_turn=avg_turn)

    # ---- 9. tapbacks
    events = []
    for typ, emoji, me, hid, cid, target, target_me in queries.tapbacks(conn, schema, s_ns, e_ns):
        is_group, dm = chat_info.get(cid, (False, None))
        if me:
            reactor = "me"
        else:
            reactor = people.of_handle(hid) if is_group else (dm or people.of_handle(hid))
        events.append((typ, emoji, reactor, target, target_me))
    standing = net_tapbacks(events)
    mine_tb = [(b, e) for b, e, r, _ in standing if r == "me"]
    recv_tb = [(b, r) for b, e, r, tm in standing if r != "me" and tm == 1]
    by_kind = Counter(mine_tb)
    top_kind = min(by_kind, key=lambda be: (-by_kind[be], be[0], be[1] or "")) if by_kind else None
    by_type = Counter(b for b, _ in mine_tb)
    fans = Counter(r for b, r in recv_tb if b == 0 and people.named(r))
    fan = min(fans, key=lambda r: (-fans[r], refs.ids.get(r, 999), r)) if fans else None
    out["tapbacks"] = section(
        len(mine_tb) >= 20, sent_total=len(mine_tb), received_total=len(recv_tb),
        your_top={"type": 2000 + top_kind[0],
                  "emoji": TAPBACK_EMOJI.get(top_kind[0]) or top_kind[1],
                  "count": by_kind[top_kind]} if top_kind else None,
        by_type_sent={str(2000 + b): by_type.get(b, 0) for b in range(7)},
        biggest_fan={"person": refs.ref(fan), "count": fans[fan]} if fan else None,
        emphasized_sent=by_type.get(4, 0))

    # ---- 13. attachments (computed before the type, which needs photo counts)
    photos_s = photos_r = videos_s = videos_r = 0
    sharers = Counter()
    for me, hid, photos, videos in queries.attachment_counts(conn, schema, s_ns, e_ns):
        photos, videos = photos or 0, videos or 0
        if me:
            photos_s += photos
            videos_s += videos
        else:
            photos_r += photos
            videos_r += videos
            k = people.of_handle(hid)
            if people.named(k):
                sharers[k] += photos + videos
    sharer = min(sharers, key=lambda k: (-sharers[k], k)) if sharers else None
    attachments = section(
        photos_s + photos_r + videos_s + videos_r >= 10,
        photos_sent=photos_s, photos_received=photos_r, videos_sent=videos_s, videos_received=videos_r,
        voice_memos_sent=sum(1 for m in msgs if m.me and m.audio),
        voice_memos_received=sum(1 for m in msgs if not m.me and m.audio),
        links_sent=sum(1 for m in msgs if m.me and m.balloon == URL_BALLOON),
        top_sharer={"person": refs.ref(sharer), "photos": sharers[sharer]} if sharer else None)

    # ---- 10. texting type + badges
    out["persona"] = section(
        True, type=personas.texting_type(your_pct if conv_total else None, your_median),
        texts_first_pct=your_pct, reply_median_sec=your_median,
        badges=personas.badges(
            late_night_pct=late_night_pct, group_share_pct=pct(my_group_sent, sent),
            tapbacks_sent=len(mine_tb), double_texts=double_total, avg_msgs_per_turn=avg_turn,
            photos_videos_sent=photos_s + videos_s, total_sent=sent))

    # ---- 11. texting twin: whoever writes most like you
    def ratio_sim(x, y):
        hi, lo = max(x, y), min(x, y)
        return 1.0 if hi == lo else math.sqrt(lo / hi)

    def mix_sim(a, b):
        ta, tb = sum(a), sum(b)
        if not ta or not tb:
            return 1.0 if ta == tb else 0.0
        return 1 - 0.5 * sum(abs(x / ta - y / tb) for x, y in zip(a, b))

    def traits(st):     # (avg length, emoji per text, laughs per text, lowercase share, period share)
        return (st.chars / st.n, st.emoji / st.n, sum(st.laughs) / st.n,
                st.lower / st.letter if st.letter else 0.0, st.period / st.n)

    me_st = styles.get("self")
    my_turn = my_turn_dm[0] / my_turn_dm[1] if my_turn_dm[1] else 0.0
    cands = [k for k in ranked if dm_ex[k] >= 200 and (not top or k != top[0])
             and k in styles and styles[k].n >= 100]
    if with_text and me_st and me_st.n >= 100 and len(cands) >= 3:
        mt = traits(me_st)

        def similarity(k):
            st = styles[k]
            tt = traits(st)
            th_turn = their_turn[k][0] / their_turn[k][1] if their_turn[k][1] else 0.0
            sims = [ratio_sim(mt[0], tt[0]), ratio_sim(mt[1], tt[1]), ratio_sim(mt[2], tt[2]),
                    mix_sim(me_st.laughs, st.laughs), 1 - abs(mt[3] - tt[3]), 1 - abs(mt[4] - tt[4]),
                    ratio_sim(my_turn, th_turn)]
            if your_median is not None and len(their_lat[k]) >= 5:
                sims.append(ratio_sim(your_median + 30, median(their_lat[k]) + 30))
            return sum(sims) / len(sims)

        scored = [(similarity(k), k) for k in cands]
        sim, twin = max(scored, key=lambda sk: (sk[0], -ranked.index(sk[1])))
        st, tt = styles[twin], traits(styles[twin])
        th_turn = their_turn[twin][0] / their_turn[twin][1] if their_turn[twin][1] else 0.0
        th_med = median(their_lat[twin]) if len(their_lat[twin]) >= 5 else None
        shared = []
        la, lb = me_st.top_laugh(), st.top_laugh()
        if la is not None and la == lb:
            shared.append(("laugh", text_stats.LAUGH_NAMES[la]))
        ea, eb = me_st.top_emoji(), st.top_emoji()
        if ea is not None and ea == eb:
            shared.append(("emoji", ea))
        if mt[3] >= 0.6 and tt[3] >= 0.6:
            shared.append(("lowercase", None))
        elif mt[3] <= 0.3 and tt[3] <= 0.3:
            shared.append(("capitals", None))
        if my_turn >= 1.8 and th_turn >= 1.8:
            shared.append(("bursts", None))
        elif my_turn <= 1.3 and th_turn <= 1.3:
            shared.append(("one_text", None))
        if mt[0] <= 25 and tt[0] <= 25:
            shared.append(("short", None))
        elif mt[0] >= 60 and tt[0] >= 60:
            shared.append(("long", None))
        if your_median is not None and th_med is not None:
            if your_median <= 120 and th_med <= 120:
                shared.append(("fast", None))
            elif your_median >= 1800 and th_med >= 1800:
                shared.append(("slow", None))
        if mt[4] >= 0.3 and tt[4] >= 0.3:
            shared.append(("periods", None))
        out["twin"] = section(True, person=refs.ref(twin), match_pct=round(sim * 100),
                              shared=[{"id": i, "value": v} for i, v in shared[:3]])
    else:
        out["twin"] = section(False)

    # ---- 12. time machine
    if len(prev) >= 100:
        prev_ranked, prev_ex, _, _ = rank(prev)
        prev_order = [k for k in prev_ranked if prev_ex[k] > 0]
        now10 = [k for k in ranked if dm_ex[k] > 0][:10]
        prev10 = set(prev_order[:10])
        climber = None
        for i, k in enumerate(now10, 1):
            was = prev_order.index(k) + 1 if k in prev_order else None
            climb = (was if was else len(prev_order) + 1) - i
            if climb > 0 and (climber is None or climb > climber[0]):
                climber = (climb, k, was, i)
        earliest_all = min(earliest_per_chat().values(), default=None)
        years = (int((end_ts - queries.apple_ns_to_unix(earliest_all)) // (365.25 * 86400))
                 if earliest_all is not None else 0)
        out["time_machine"] = section(
            True, new_in_top10=[refs.ref(k) for k in now10 if k not in prev10],
            biggest_climber={"person": refs.ref(climber[1]), "from": climber[2], "to": climber[3]}
            if climber else None,
            years_of_history=years)
    else:
        out["time_machine"] = section(False)

    out["attachments"] = attachments

    # ---- 14. words (text mode only)
    if with_text and words is not None:
        lm = longest[1] if longest else None
        out["words"] = section(
            True, top_emoji=words.top_emoji(), slang=words.top_slang(),
            laughs=words.laugh_counts(),
            longest={"chars": longest[0], "person": recipient(lm), "date": lm.local.date().isoformat()}
            if lm else None)
    else:
        out["words"] = section(False)

    order = ["meta", "intro", "totals", "top_people", "number_one", "groups", "clock", "topography",
             "replies", "starts", "tapbacks", "persona", "twin", "time_machine", "attachments", "words"]
    return {k: out[k] for k in order}
