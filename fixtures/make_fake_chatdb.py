"""Build a fake Messages chat.db and AddressBook for development and tests.

Every person, number and message here is invented. The schema mirrors the columns of
the real macOS databases that the extractor reads.

Run: /usr/bin/python3 -I fixtures/make_fake_chatdb.py [OUT_DIR]
Writes OUT_DIR/chat.db and OUT_DIR/AddressBook/Sources/<uuid>/AddressBook-v22.abcddb
(default OUT_DIR: fixtures/fake).
"""
import math
import random
import sqlite3
import struct
import sys
import zlib
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

SEED = 20261207
TZ = ZoneInfo("America/New_York")
NOW = datetime(2026, 12, 7, 21, 14, tzinfo=TZ)   # the fixed "run time" tests use
APPLE_EPOCH = 978307200
AB_SOURCE = "4F1C2B9E-7A3D-4C55-9E2B-0D6A1F3C8B71"
URL_BALLOON = "com.apple.messages.URLBalloonProvider"

# --------------------------------------------------------------------------- schema

CHAT_DB_SCHEMA = """
CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE, id TEXT NOT NULL,
  country TEXT, service TEXT NOT NULL, uncanonicalized_id TEXT, person_centric_id TEXT);
CREATE TABLE chat (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL,
  style INTEGER, state INTEGER, account_id TEXT, chat_identifier TEXT, service_name TEXT,
  room_name TEXT, display_name TEXT, group_id TEXT);
CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL,
  text TEXT, replace INTEGER DEFAULT 0, service_center TEXT, handle_id INTEGER DEFAULT 0,
  subject TEXT, country TEXT, attributedBody BLOB, version INTEGER DEFAULT 0,
  type INTEGER DEFAULT 0, service TEXT, account TEXT, error INTEGER DEFAULT 0,
  date INTEGER, date_read INTEGER, date_delivered INTEGER, is_delivered INTEGER DEFAULT 0,
  is_finished INTEGER DEFAULT 0, is_from_me INTEGER DEFAULT 0, is_read INTEGER DEFAULT 0,
  is_audio_message INTEGER DEFAULT 0, cache_has_attachments INTEGER DEFAULT 0,
  item_type INTEGER DEFAULT 0, group_title TEXT, group_action_type INTEGER DEFAULT 0,
  associated_message_guid TEXT, associated_message_type INTEGER DEFAULT 0,
  balloon_bundle_id TEXT, payload_data BLOB, thread_originator_guid TEXT,
  date_retracted INTEGER DEFAULT 0, date_edited INTEGER DEFAULT 0,
  associated_message_emoji TEXT);
CREATE TABLE chat_message_join (chat_id INTEGER REFERENCES chat (ROWID),
  message_id INTEGER REFERENCES message (ROWID), message_date INTEGER DEFAULT 0,
  PRIMARY KEY (chat_id, message_id));
CREATE TABLE chat_handle_join (chat_id INTEGER REFERENCES chat (ROWID),
  handle_id INTEGER REFERENCES handle (ROWID), UNIQUE(chat_id, handle_id));
CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL,
  created_date INTEGER DEFAULT 0, filename TEXT, uti TEXT, mime_type TEXT,
  transfer_name TEXT, total_bytes INTEGER DEFAULT 0, is_sticker INTEGER DEFAULT 0);
CREATE TABLE message_attachment_join (message_id INTEGER REFERENCES message (ROWID),
  attachment_id INTEGER REFERENCES attachment (ROWID), UNIQUE(message_id, attachment_id));
CREATE INDEX message_idx_date ON message(date);
CREATE INDEX chat_message_join_idx_message_id ON chat_message_join(message_id);
"""

AB_SCHEMA = """
CREATE TABLE ZABCDRECORD (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZFIRSTNAME VARCHAR,
  ZLASTNAME VARCHAR, ZNICKNAME VARCHAR, ZORGANIZATION VARCHAR,
  ZCONTAINERWHERECONTACTISME INTEGER);
CREATE TABLE ZABCDPHONENUMBER (Z_PK INTEGER PRIMARY KEY, ZOWNER INTEGER,
  ZFULLNUMBER VARCHAR, ZLABEL VARCHAR);
CREATE TABLE ZABCDEMAILADDRESS (Z_PK INTEGER PRIMARY KEY, ZOWNER INTEGER,
  ZADDRESS VARCHAR, ZADDRESSNORMALIZED VARCHAR);
"""


# ------------------------------------------------------------ attributedBody encoding

def typedstream(text):
    """Encode text the way Messages stores it in message.attributedBody
    (an NSAttributedString archived with NSArchiver's typedstream format)."""
    raw = text.encode("utf-8")
    n = len(raw)
    if n < 0x80:
        length = bytes([n])
    elif n < 0x10000:
        length = b"\x81" + struct.pack("<H", n)
    else:
        length = b"\x82" + struct.pack("<I", n)
    head = (b"\x04\x0bstreamtyped\x81\xe8\x03\x84\x01@\x84\x84\x84\x12NSAttributedString\x00"
            b"\x84\x84\x08NSObject\x00\x85\x92\x84\x84\x84\x08NSString\x01\x94\x84\x01+")
    utf16_len = len(text.encode("utf-16-le")) // 2
    if utf16_len < 0x80:
        run = bytes([utf16_len])
    elif utf16_len < 0x10000:
        run = b"\x81" + struct.pack("<H", utf16_len)
    else:
        run = b"\x82" + struct.pack("<I", utf16_len)
    tail = (b"\x86\x84\x02iI\x01" + run + b"\x92\x84\x84\x84\x0cNSDictionary\x00\x94\x84\x01i\x01"
            b"\x92\x84\x96\x96\x1d__kIMMessagePartAttributeName\x86\x92\x84\x84\x84\x08NSNumber\x00"
            b"\x84\x84\x07NSValue\x00\x94\x84\x01*\x84\x99\x99\x00\x86\x86\x86")
    return head + length + raw + tail


# ------------------------------------------------------------------------- the cast

def hours(kind):
    """24 relative weights for when conversations start."""
    shapes = {
        "night": [6, 4, 2, 1, .3, .1, .1, .3, .8, 1.5, 2, 2.5, 3, 3, 3, 3, 3.5, 4, 5, 6, 7, 8, 9, 8],
        "day": [.2, .1, 0, 0, 0, .1, 1, 4, 6, 7, 7, 6, 6, 6, 6, 5, 5, 5, 4, 3, 2, 1.5, 1, .5],
        "evening": [1, .5, .2, .1, 0, 0, .2, .8, 1.5, 2, 2.5, 3, 4, 3.5, 3, 3.5, 4.5, 6, 7.5, 8, 7.5, 6, 4, 2],
    }
    return shapes[kind]


# Each person: contact info, the handles Messages uses, and how they text.
# rates = expected conversations per day, by year (years absent = 0).
PEOPLE = [
    dict(key="maya", first="Maya", last="Chen", phones=["+1 (215) 555-0101"],
         emails=["maya.chen@example.com"],
         handles=[("+12155550101", .8), ("maya.chen@example.com", .2)],
         rates={2019: .05, 2020: .08, 2021: .1, 2022: .15, 2023: .25, 2024: .4, 2025: .9, 2026: 1.3},
         me_start=.5, my_lat=60, their_lat=90, hours="night", turns=4, burst=2.2),
    dict(key="jordan", first="Jordan", last="Park", phones=["215-555-0102"], emails=[],
         handles=[("+12155550102", 1)],
         rates={2022: .1, 2023: .2, 2024: .3, 2025: .7, 2026: .75},
         me_start=.4, my_lat=240, their_lat=180, hours="evening", turns=3, burst=1.8),
    dict(key="mom", first="Mom", last="", phones=["(215) 555-0103"], emails=[],
         handles=[("+12155550103", 1)],
         rates={2019: .05, 2020: .05, 2021: .05, 2022: .05, 2023: .1, 2024: .2, 2025: .45, 2026: .5},
         me_start=.25, my_lat=600, their_lat=30, hours="day", turns=3, burst=1.6),
    dict(key="priya", first="Priya", last="Shah", phones=["+12155550104"], emails=[],
         handles=[("+12155550104", 1)],
         rates={2025: .03, 2026: .55},
         me_start=.7, my_lat=120, their_lat=150, hours="night", turns=3, burst=2.4),
    dict(key="leo", first="Leo", last="Alvarez", phones=["+12155550105"],
         emails=["leo@example.com"], handles=[("+12155550105", .7), ("leo@example.com", .3)],
         rates={2024: .2, 2025: .4, 2026: .4},
         me_start=.65, my_lat=300, their_lat=400, hours="evening", turns=3, burst=1.7),
    dict(key="sam_r", first="Sam", last="Rivera", phones=["+12155550106"], emails=[],
         handles=[("+12155550106", 1)],
         rates={2025: .3, 2026: .35},
         me_start=.2, my_lat=9000, their_lat=200, hours="day", turns=2, burst=1.5),
    dict(key="ava", first="Ava", last="Kim", phones=["+12155550107"], emails=[],
         handles=[("+12155550107", 1)],
         rates={2025: .02, 2026: .2},
         me_start=.5, my_lat=200, their_lat=200, hours="evening", turns=3, burst=1.5),
    dict(key="dev", first="Dev", last="Mehta", phones=["+12155550108"], emails=[],
         handles=[("+12155550108", 1)],
         rates={2021: .1, 2022: .2, 2023: .3, 2024: .5, 2025: .6, 2026: .04},
         me_start=.5, my_lat=200, their_lat=200, hours="evening", turns=3, burst=1.6),
    dict(key="nina", first="Nina", last="Ortiz", phones=["(215) 555-0109"], emails=[],
         handles=[("+12155550109", 1)],
         rates={2025: .25, 2026: .08},
         me_start=.5, my_lat=500, their_lat=500, hours="day", turns=2, burst=1.4),
    dict(key="theo", first="Theo", last="Brooks", phones=["+12155550110"], emails=[],
         handles=[("+12155550110", 1)],
         rates={2025: .2, 2026: .1},
         me_start=.5, my_lat=300, their_lat=300, hours="evening", turns=2, burst=1.4),
    dict(key="grace", first="Grace", last="Lee", phones=["+12155550111"], emails=[],
         handles=[("+12155550111", 1)],
         rates={2025: .15, 2026: .2},
         me_start=.3, my_lat=300, their_lat=300, hours="day", turns=2, burst=2.5, photos=.35),
    dict(key="sam_t", first="Sam", last="Taylor", phones=["+12155550112"], emails=[],
         handles=[("+12155550112", 1)],
         rates={2025: .1, 2026: .12},
         me_start=.5, my_lat=400, their_lat=400, hours="evening", turns=2, burst=1.3),
    dict(key="ben", first="Ben", last="Ng", phones=["+12155550113"], emails=[], handles=[],
         rates={}, me_start=.5, my_lat=300, their_lat=300, hours="evening", turns=2, burst=1.5),
    dict(key="dad", first="Dad", last="", phones=["+12155550114"], emails=[], handles=[],
         rates={}, me_start=.5, my_lat=300, their_lat=300, hours="day", turns=2, burst=1.2),
    dict(key="oldfriend", first="Casey", last="Wu", phones=["+12155550115"], emails=[],
         handles=[("+12155550115", 1)],
         rates={2019: .1, 2020: .1, 2021: .05},
         me_start=.5, my_lat=300, their_lat=300, hours="evening", turns=2, burst=1.3),
    # Not in contacts, but a real two-way friend who is new this year.
    dict(key="unknown_friend", first=None, last=None, phones=[], emails=[],
         handles=[("+12675554417", 1)], rates={2026: .3},
         me_start=.5, my_lat=200, their_lat=200, hours="night", turns=3, burst=1.6),
]

ME = dict(first="Alex", last="Rivera", phones=["+1 215 555 0100"], emails=["alex.me@example.com"])

GROUPS = [
    dict(key="boys", name="the boys 🏀", members=["jordan", "leo", "theo", "ben", "sam_t", "dev"],
         rates={2024: .3, 2025: .7, 2026: .85}, me_weight=1.1, turns=7),
    dict(key="girls", name=None, members=["maya", "priya", "ava", "grace"],
         rates={2025: .2, 2026: .45}, me_weight=1.0, turns=6, hearts="ava"),
    dict(key="fam", name="fam", members=["mom", "dad"],
         rates={2023: .1, 2024: .1, 2025: .2, 2026: .25}, me_weight=.8, turns=4),
    dict(key="tiny", name="ski trip", members=["nina", "theo"],
         rates={2025: .05, 2026: .002}, me_weight=1, turns=3),
]

SHORT_CODES = [("72975", 2.5 / 7), ("32665", .5 / 7)]   # 2FA senders, per day
SPAMMER = ("+16105550123", .35)                       # one-way sender, never answered
SELF_NOTES = .08                                      # texts to your own number, per day

TAPBACK_MIX = [(2003, .40), (2000, .27), (2001, .14), (2004, .12), (2005, .02), (2002, .01), (2006, .04)]
CUSTOM_EMOJI = ["🔥", "🫶", "🥲"]


# ----------------------------------------------------------------------- text bits

MY_LINES = [
    "lowkey yes", "lol", "lmao no", "omw", "wait what 😭", "😭😭", "💀", "ok lowkey that's fire",
    "haha true", "can't tonight", "🙏", "sounds good", "lmaooo", "I'm so tired", "lowkey miss you",
    "did you see that", "send it", "🫡", "bet", "where are you", "be there in 10", "❤️",
    "that's crazy lol", "no way 💀", "hahaha", "lowkey obsessed", "ugh fine", "yes!!",
]
THEIR_LINES = [
    "ok", "yes", "lol", "haha", "omg", "are you coming", "call me later", "😂", "love that",
    "what time", "on my way", "thank you!!", "no worries", "same", "wait really", "👍",
    "that's so funny", "did you eat", "good night", "hahaha", "LOL", "can you send it",
    "lowkey same",
]
RARE_PRIVATE = "my hematology appointment got moved"   # sent < 15 times: must never surface
LONG_MESSAGE = ("ok so here's the full story " + "and then it kept going " * 70).strip()


# -------------------------------------------------------------------------- builder

class Gen:
    def __init__(self, seed=SEED):
        self.r = random.Random(seed)
        self.msgs = []     # dicts, sorted by time before writing

    def guid(self):
        return "%08X-%04X-%04X-%04X-%012X" % tuple(
            self.r.getrandbits(b) for b in (32, 16, 16, 16, 48))

    def poisson(self, lam):
        if lam <= 0:
            return 0
        L, k, p = math.exp(-lam), 0, 1.0
        while True:
            p *= self.r.random()
            if p <= L:
                return k
            k += 1

    def geometric(self, mean):
        # number of extra items, mean `mean` (>= 0)
        if mean <= 0:
            return 0
        p = 1 / (1 + mean)
        n = 0
        while self.r.random() > p:
            n += 1
        return n

    def lognormal(self, median, sigma=1.0):
        return median * math.exp(self.r.gauss(0, sigma))

    def hour(self, kind):
        return self.r.choices(range(24), weights=hours(kind))[0]

    def add(self, t, chat, sender, text=None, **kw):
        m = dict(t=t, chat=chat, sender=sender, text=text, guid=self.guid(), **kw)
        self.msgs.append(m)
        return m

    def line(self, sender, signature_ok=True):
        r = self.r.random()
        if sender == "me":
            if r < .016:
                return "check this out https://example.com/article/%d" % self.r.randint(1, 999)
            return self.r.choice(MY_LINES)
        return self.r.choice(THEIR_LINES)


def day_factor(d):
    doy = d.timetuple().tm_yday
    summer = .75 if 152 <= doy <= 235 else 1.0
    weekend = 1.2 if d.weekday() >= 4 else 1.0
    return summer * weekend


def build(out_dir=None):
    out = Path(out_dir) if out_dir else Path(__file__).resolve().parent / "fake"
    g = Gen()
    r = g.r
    people = {p["key"]: p for p in PEOPLE}
    start = datetime(2019, 1, 1, tzinfo=TZ)

    def emit_turn(t, chat, sender, burst, photos=.05, allow_double=True):
        """Emit one turn; returns time of the last message."""
        n = 1 + g.geometric(burst - 1)
        for _ in range(n):
            kw = {}
            text = g.line(sender)
            x = r.random()
            if x < photos:
                kw["attachments"] = [r.choice(["image/jpeg", "image/heic", "image/jpeg"])]
                text = "￼"
            elif x < photos + .012:
                kw["attachments"] = ["video/quicktime"]
                text = "￼"
            elif x < photos + .022:
                kw["attachments"] = ["image/png"]
                kw["sticker"] = True
                text = "￼"
            elif x < photos + .027:
                kw["attachments"] = ["audio/x-caf"]
                kw["audio"] = True
                text = "￼"
            if text.startswith("check this out https://"):
                kw["balloon"] = URL_BALLOON
            g.add(t, chat, sender, text, **kw)
            t += timedelta(seconds=max(3, r.expovariate(1 / 35)))
        if sender == "me" and allow_double and r.random() < .05:
            t += timedelta(minutes=r.uniform(35, 240))       # a real double text
            g.add(t, chat, "me", r.choice(["hello??", "helloooo", "you alive?", "?"]))
        return t

    def tapback(target, reactor, chat, when, kind=None):
        kind = kind or r.choices([k for k, _ in TAPBACK_MIX], weights=[w for _, w in TAPBACK_MIX])[0]
        emoji = r.choice(CUSTOM_EMOJI) if kind == 2006 else None
        g.add(when, chat, reactor, None, tap=kind, target=target["guid"], emoji=emoji)
        if r.random() < .05:   # changed their mind
            g.add(when + timedelta(seconds=20), chat, reactor, None, tap=kind + 1000,
                  target=target["guid"], emoji=emoji)
            if r.random() < .5:
                g.add(when + timedelta(seconds=40), chat, reactor, None, tap=2003, target=target["guid"])

    # ---- one-on-one conversations
    day = start
    while day < NOW:
        f = day_factor(day)
        for p in PEOPLE:
            lam = p["rates"].get(day.year, 0) * f
            for _ in range(g.poisson(lam)):
                hdl = r.choices([h for h, _ in p["handles"]], weights=[w for _, w in p["handles"]])[0]
                chat = ("dm", hdl)
                t = day + timedelta(hours=g.hour(p["hours"]), minutes=r.uniform(0, 59))
                sender = "me" if r.random() < p["me_start"] else hdl
                n_turns = 1 + g.geometric(p["turns"] - 1)
                for _ in range(n_turns):
                    if t >= NOW:
                        break
                    burst = 2.3 if sender == "me" else p["burst"]
                    first_idx = len(g.msgs)
                    t = emit_turn(t, chat, sender, burst, photos=p.get("photos", .05))
                    # tapbacks on this turn
                    for m in g.msgs[first_idx:]:
                        if m.get("tap") or m["sender"] != sender:
                            continue
                        if sender != "me" and r.random() < .08:
                            tapback(m, "me", chat, m["t"] + timedelta(seconds=30))
                        elif sender == "me" and r.random() < .06:
                            tapback(m, hdl, chat, m["t"] + timedelta(seconds=45))
                    other = hdl if sender == "me" else "me"
                    med = p["my_lat"] if other == "me" else p["their_lat"]
                    lat = g.lognormal(med, 1.1)
                    if lat > 30 * 3600:
                        break                                   # left on read
                    t += timedelta(seconds=lat)
                    sender = other
        day += timedelta(days=1)

    # ---- group chats
    day = start
    while day < NOW:
        f = day_factor(day)
        for grp in GROUPS:
            lam = grp["rates"].get(day.year, 0) * f
            members = ["me"] + [people[k]["phones"] and _e164(people[k]["phones"][0]) for k in grp["members"]]
            weights = [grp["me_weight"]] + [1.0] * len(grp["members"])
            for _ in range(g.poisson(lam)):
                t = day + timedelta(hours=g.hour("evening"), minutes=r.uniform(0, 59))
                prev = None
                for _ in range(1 + g.geometric(grp["turns"] - 1)):
                    if t >= NOW:
                        break
                    choices = [(m, w) for m, w in zip(members, weights) if m != prev]
                    sender = r.choices([c for c, _ in choices], weights=[w for _, w in choices])[0]
                    first_idx = len(g.msgs)
                    t = emit_turn(t, ("group", grp["key"]), sender, 1.6, allow_double=False)
                    for m in g.msgs[first_idx:]:
                        if m.get("tap"):
                            continue
                        if sender == "me" and grp.get("hearts") and r.random() < .35:
                            tapback(m, _e164(people[grp["hearts"]]["phones"][0]), ("group", grp["key"]),
                                    m["t"] + timedelta(seconds=50), kind=2000)
                        elif sender != "me" and r.random() < .05:
                            tapback(m, "me", ("group", grp["key"]), m["t"] + timedelta(seconds=30))
                    t += timedelta(seconds=g.lognormal(150, 1.0))
                    prev = sender
        # group events: renames, people joining
        if r.random() < .004:
            grp = r.choice(GROUPS)
            if grp["rates"].get(day.year):
                g.add(day + timedelta(hours=12), ("group", grp["key"]), "me", None, item_type=r.choice([1, 2]))
        day += timedelta(days=1)

    # ---- noise: 2FA short codes, a one-way spammer, notes to self
    day = start
    me_phone = _e164(ME["phones"][0])
    while day < NOW:
        if day.year >= 2025:
            for code, lam in SHORT_CODES:
                for _ in range(g.poisson(lam)):
                    t = day + timedelta(hours=r.uniform(7, 23))
                    g.add(t, ("dm", code), code, "Your verification code is %06d. Don't share it." % r.randint(0, 999999))
            for _ in range(g.poisson(SPAMMER[1])):
                g.add(day + timedelta(hours=r.uniform(9, 20)), ("dm", SPAMMER[0]), SPAMMER[0],
                      "You've won a gift card! Reply YES to claim")
            for _ in range(g.poisson(SELF_NOTES)):
                g.add(day + timedelta(hours=r.uniform(8, 23)), ("dm", me_phone), "me", "note to self: buy milk")
        day += timedelta(days=1)

    # ---- fixed moments the tests rely on
    first = g.add(datetime(2026, 1, 1, 0, 0, 41, tzinfo=TZ), ("dm", "+12155550101"), "me",
                  "HAPPY NEW YEAR 🎉🎉 where did you go", force_body_only=True)
    g.add(datetime(2026, 4, 18, 23, 2, tzinfo=TZ), ("dm", "+12155550102"), "me", LONG_MESSAGE)
    for i in range(5):    # a private word sent only 5 times: must never surface
        g.add(datetime(2026, 3, 3 + i, 14, 5, tzinfo=TZ), ("dm", "+12155550101"), "me", RARE_PRIVATE)
    # make sure nothing of ours is earlier in 2026 than the fixed first text
    g.msgs = [m for m in g.msgs if not (m["t"].year == 2026 and m["t"] < first["t"] and m is not first)]

    write_chat_db(g, out / "chat.db")
    write_addressbook(out / "AddressBook" / "Sources" / AB_SOURCE / "AddressBook-v22.abcddb")
    return out


def _e164(s):
    digits = "".join(ch for ch in s if ch.isdigit())
    if len(digits) == 10:
        digits = "1" + digits
    return "+" + digits


def to_apple_ns(t):
    return int((t.timestamp() - APPLE_EPOCH) * 1e9)


def write_chat_db(g, path):
    r = random.Random(SEED + 1)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    db = sqlite3.connect(path)
    db.executescript(CHAT_DB_SCHEMA)
    people = {p["key"]: p for p in PEOPLE}

    handle_ids = {}

    def handle(hid):
        if hid not in handle_ids:
            service = "SMS" if hid.isdigit() else "iMessage"
            cur = db.execute("INSERT INTO handle (id, service, country) VALUES (?,?,?)", (hid, service, "us"))
            handle_ids[hid] = cur.lastrowid
        return handle_ids[hid]

    chat_ids = {}

    def chat(key):
        if key in chat_ids:
            return chat_ids[key]
        kind, ident = key
        if kind == "dm":
            cur = db.execute("INSERT INTO chat (guid, style, chat_identifier, service_name, display_name)"
                             " VALUES (?,?,?,?,?)", ("iMessage;-;" + ident, 45, ident, "iMessage", ""))
            db.execute("INSERT INTO chat_handle_join VALUES (?,?)", (cur.lastrowid, handle(ident)))
        else:
            grp = next(x for x in GROUPS if x["key"] == ident)
            cid = "chat%d" % r.getrandbits(48)
            cur = db.execute("INSERT INTO chat (guid, style, chat_identifier, service_name, display_name)"
                             " VALUES (?,?,?,?,?)", ("iMessage;+;" + cid, 43, cid, "iMessage", grp["name"] or ""))
            for k in grp["members"]:
                db.execute("INSERT INTO chat_handle_join VALUES (?,?)",
                           (cur.lastrowid, handle(_e164(people[k]["phones"][0]))))
        chat_ids[key] = cur.lastrowid
        return cur.lastrowid

    g.msgs.sort(key=lambda m: m["t"])
    for m in g.msgs:
        cid = chat(m["chat"])
        from_me = 1 if m["sender"] == "me" else 0
        if m["chat"][0] == "dm":
            hid = handle(m["chat"][1])
        else:
            hid = 0 if from_me else handle(m["sender"])
        date = to_apple_ns(m["t"]) + r.randint(0, 999)
        text = m["text"]
        body = typedstream(text) if text else None
        tap = m.get("tap", 0)
        if tap:
            verb = {0: "Loved", 1: "Liked", 2: "Disliked", 3: "Laughed at", 4: "Emphasized",
                    5: "Questioned", 6: "Reacted to"}[tap % 1000]
            text = ("Removed a heart from" if tap >= 3000 else verb) + " a message"
            body = typedstream(text)
        retracted = edited = 0
        if not tap and from_me and text and not m.get("force_body_only") and r.random() < .003:
            retracted = date + 60 * 10**9
            text, body = None, None
        elif not tap and text and r.random() < .01:
            edited = date + 30 * 10**9
        if m.get("force_body_only") or (text and not tap and r.random() < .4):
            text = None                 # newer macOS: only attributedBody is filled
        atts = m.get("attachments", [])
        cur = db.execute(
            "INSERT INTO message (guid, text, attributedBody, handle_id, service, date, date_read,"
            " date_delivered, is_from_me, is_audio_message, cache_has_attachments, item_type,"
            " associated_message_guid, associated_message_type, associated_message_emoji,"
            " balloon_bundle_id, date_retracted, date_edited)"
            " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (m["guid"], text, body, hid, "iMessage", date, date + 5 * 10**9, date + 10**9, from_me,
             1 if m.get("audio") else 0, 1 if atts else 0, m.get("item_type", 0),
             ("p:0/" + m["target"]) if tap else None, tap, m.get("emoji"),
             m.get("balloon"), retracted, edited))
        mid = cur.lastrowid
        db.execute("INSERT INTO chat_message_join VALUES (?,?,?)", (cid, mid, date))
        for mime in atts:
            ext = {"image/jpeg": "jpeg", "image/heic": "heic", "video/quicktime": "mov",
                   "image/png": "png", "audio/x-caf": "caf"}[mime]
            a = db.execute("INSERT INTO attachment (guid, filename, mime_type, transfer_name, is_sticker)"
                           " VALUES (?,?,?,?,?)",
                           ("at_" + m["guid"], "~/Library/Messages/Attachments/x/IMG.%s" % ext, mime,
                            "IMG.%s" % ext, 1 if m.get("sticker") else 0))
            db.execute("INSERT INTO message_attachment_join VALUES (?,?)", (mid, a.lastrowid))
    db.commit()
    db.close()


def write_addressbook(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    db = sqlite3.connect(path)
    db.executescript(AB_SCHEMA)
    pk = 0
    for person, is_me in [(ME, True)] + [(p, False) for p in PEOPLE if p["first"]]:
        pk += 1
        db.execute("INSERT INTO ZABCDRECORD VALUES (?,?,?,?,?,?,?)",
                   (pk, 22, person["first"], person["last"] or None, None, None, 1 if is_me else None))
        for ph in person["phones"]:
            db.execute("INSERT INTO ZABCDPHONENUMBER (ZOWNER, ZFULLNUMBER, ZLABEL) VALUES (?,?,?)",
                       (pk, ph, "_$!<Mobile>!$_"))
        for em in person["emails"]:
            db.execute("INSERT INTO ZABCDEMAILADDRESS (ZOWNER, ZADDRESS, ZADDRESSNORMALIZED) VALUES (?,?,?)",
                       (pk, em, em.lower()))
    add_photos(db, path.parent)
    db.commit()
    db.close()


# ------------------------------------------------------------ contact photos
# The fake people get made-up "portraits" (a head-and-shoulders silhouette on a colour),
# stored every way macOS stores contact photos, so the reader's photo code is exercised.

def fake_portrait(hue, size=96):
    """A small PNG, written with the standard library only."""
    import colorsys
    bg1 = colorsys.hsv_to_rgb(hue / 360, .55, .85)
    bg2 = colorsys.hsv_to_rgb(hue / 360, .7, .45)
    fg = colorsys.hsv_to_rgb(hue / 360, .2, .97)
    rows = []
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            t = y / (size - 1)
            c = [a + (b - a) * t for a, b in zip(bg1, bg2)]
            head = (x - size * .5) ** 2 + (y - size * .4) ** 2 < (size * .18) ** 2
            body = (x - size * .5) ** 2 / (size * .34) ** 2 + (y - size * 1.02) ** 2 / (size * .4) ** 2 < 1
            if head or body:
                c = fg
            row += bytes(int(v * 255) for v in c)
        rows.append(bytes(row))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


PHOTO_UUIDS = {"jordan": "8C1E2F40-3B5D-4A6E-9F70-1A2B3C4D5E6F"}


def add_photos(db, source_dir):
    db.executescript("""
        ALTER TABLE ZABCDRECORD ADD COLUMN ZTHUMBNAILIMAGEDATA BLOB;
        ALTER TABLE ZABCDRECORD ADD COLUMN ZIMAGEDATA BLOB;
        ALTER TABLE ZABCDRECORD ADD COLUMN ZUNIQUEID VARCHAR;""")
    pks = {row[1]: row[0] for row in db.execute("SELECT Z_PK, ZFIRSTNAME FROM ZABCDRECORD")}
    def put(first, col, value):
        db.execute("UPDATE ZABCDRECORD SET %s = ? WHERE Z_PK = ?" % col, (value, pks[first]))
    # Core Data inline blob: a 0x01 byte, then the image.
    put("Alex", "ZTHUMBNAILIMAGEDATA", b"\x01" + fake_portrait(210))
    put("Maya", "ZTHUMBNAILIMAGEDATA", b"\x01" + fake_portrait(330))
    # Core Data external blob: a 0x02 byte, then the file's UUID; the file sits in the
    # store's hidden support folder.
    ext = source_dir / ".AddressBook-v22_SUPPORT" / "_EXTERNAL_DATA"
    ext.mkdir(parents=True, exist_ok=True)
    (ext / PHOTO_UUIDS["jordan"]).write_bytes(fake_portrait(140))
    put("Jordan", "ZIMAGEDATA", b"\x02" + PHOTO_UUIDS["jordan"].encode() + b"\x00")
    # Older layout: a plain file named after the contact's unique id in Images/.
    uid = "5D0C9A1E-77B2-4E3F-8A61-2C9D4B7E1F30"
    put("Priya", "ZUNIQUEID", uid + ":ABPerson")
    (source_dir / "Images").mkdir(exist_ok=True)
    (source_dir / "Images" / uid).write_bytes(fake_portrait(45))
    # Mom and the rest: no photo, so they keep their initials.


if __name__ == "__main__":
    out = build(sys.argv[1] if len(sys.argv) > 1 else None)
    db = sqlite3.connect(out / "chat.db")
    n = db.execute("SELECT COUNT(*) FROM message").fetchone()[0]
    n26 = db.execute("SELECT COUNT(*) FROM message WHERE date >= ? AND associated_message_type = 0",
                     (to_apple_ns(datetime(2026, 1, 1, tzinfo=TZ)),)).fetchone()[0]
    n25 = db.execute("SELECT COUNT(*) FROM message WHERE date >= ? AND date < ? AND associated_message_type = 0",
                     (to_apple_ns(datetime(2025, 1, 1, tzinfo=TZ)), to_apple_ns(datetime(2026, 1, 1, tzinfo=TZ)))).fetchone()[0]
    print("wrote %s: %d rows (%d messages in 2025, %d in 2026)" % (out, n, n25, n26))
