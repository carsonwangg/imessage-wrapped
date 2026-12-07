"""Parity tests: the Swift extractor (app/Sources/Extractor) must produce the same stats as
the Python reference (extractor/), on the fake fixture and on variants of it.

  /usr/bin/python3 -I -B -m unittest discover -s tests -v

Builds app/build/wrapped-cli with app/build_cli.sh (skipped when swiftc isn't installed;
rebuilt only when a Swift source is newer than the binary).
"""
import json
import math
import os
import random
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
EXTRACTOR = ROOT / "extractor"
APP = ROOT / "app"
CLI = APP / "build" / "wrapped-cli"
SWIFT_DIRS = [APP / "Sources" / "Extractor", APP / "Sources" / "ExtractorCLI"]
sys.path.insert(0, str(EXTRACTOR))
sys.path.insert(0, str(ROOT / "fixtures"))

import make_fake_chatdb as fixture  # noqa: E402
import metrics  # noqa: E402
import text_stats  # noqa: E402
from contacts import is_short_code, normalize_handle, normalize_phone  # noqa: E402

NOW = "2026-12-07T21:14:00"
TZ = "America/New_York"
FLOAT_TOL = 0.051
HAVE_SWIFTC = shutil.which("swiftc") is not None


# ------------------------------------------------------------------ build + run helpers

def build_cli():
    sources = [p for d in SWIFT_DIRS for p in d.glob("*.swift")] + [APP / "build_cli.sh"]
    if CLI.exists() and all(p.stat().st_mtime <= CLI.stat().st_mtime for p in sources):
        return
    res = subprocess.run(["bash", str(APP / "build_cli.sh")], cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        raise AssertionError("Swift build failed:\n" + res.stdout + res.stderr)
    if "warning:" in res.stderr:
        raise AssertionError("Swift build has warnings:\n" + res.stderr)


def run_both(fix, *args):
    """Run Python and Swift on the same fixture and flags; return both parsed outputs."""
    out = []
    for name, cmd in (("python", ["/usr/bin/python3", "-I", "-B", str(EXTRACTOR / "wrapped.py")]),
                      ("swift", [str(CLI)])):
        path = Path(TMP.name) / ("%s.json" % name)
        if path.exists():
            path.unlink()
        res = subprocess.run(cmd + ["--db", str(fix / "chat.db"), "--contacts-dir", str(fix / "AddressBook"),
                                    *args, "--out", str(path)], capture_output=True, text=True)
        if res.returncode != 0:
            raise AssertionError("%s extractor failed (%s):\n%s" % (name, " ".join(args), res.stderr))
        out.append(json.loads(path.read_text(encoding="utf-8")))
    return out


def diff(a, b, path="$"):
    """First difference between two parsed JSON documents, or None. Numbers may differ by
    FLOAT_TOL when either side is a float (Python round() vs Swift); bools must stay bools."""
    if isinstance(a, bool) or isinstance(b, bool):
        return None if (type(a) is type(b) and a == b) else "%s: %r != %r" % (path, a, b)
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        if isinstance(a, int) and isinstance(b, int):
            return None if a == b else "%s: %r != %r" % (path, a, b)
        return None if abs(a - b) <= FLOAT_TOL else "%s: %r != %r" % (path, a, b)
    if type(a) is not type(b):
        return "%s: %r != %r" % (path, a, b)
    if isinstance(a, dict):
        if list(a) != list(b):
            return "%s: keys %r != %r" % (path, list(a), list(b))
        for k in a:
            d = diff(a[k], b[k], "%s.%s" % (path, k))
            if d:
                return d
        return None
    if isinstance(a, list):
        if len(a) != len(b):
            return "%s: length %d != %d" % (path, len(a), len(b))
        for i, (x, y) in enumerate(zip(a, b)):
            d = diff(x, y, "%s[%d]" % (path, i))
            if d:
                return d
        return None
    return None if a == b else "%s: %r != %r" % (path, a, b)


# ---------------------------------------------------------------------- fixture variants

def apple_ns(dt):
    return int((dt.timestamp() - fixture.APPLE_EPOCH) * 1e9)


def build_old_schema(base, out):
    """Older macOS: none of the optional columns the extractor falls back on."""
    shutil.copytree(base, out)
    db = sqlite3.connect(out / "chat.db")
    for col in ("date_retracted", "associated_message_emoji", "item_type", "is_audio_message",
                "balloon_bundle_id", "attributedBody"):
        db.execute("ALTER TABLE message DROP COLUMN %s" % col)
    db.execute("ALTER TABLE attachment DROP COLUMN is_sticker")
    db.commit()
    db.close()
    ab = next((out / "AddressBook").glob("Sources/*/AddressBook-v22.abcddb"))
    db = sqlite3.connect(ab)
    for table, col in (("ZABCDRECORD", "ZNICKNAME"), ("ZABCDRECORD", "ZORGANIZATION"),
                       ("ZABCDRECORD", "ZCONTAINERWHERECONTACTISME"),
                       ("ZABCDEMAILADDRESS", "ZADDRESSNORMALIZED")):
        db.execute("ALTER TABLE %s DROP COLUMN %s" % (table, col))
    db.commit()
    db.close()


def build_body_only(base, out):
    """Newer macOS: message.text is never filled, only attributedBody."""
    shutil.copytree(base, out)
    db = sqlite3.connect(out / "chat.db")
    db.execute("UPDATE message SET text = NULL")
    db.commit()
    db.close()


MY_EDGE_TEXTS = [
    "👩‍💻 ship it 🇺🇸🇨🇦 👍🏽👍🏽 ❤️ ⭐️ ✌🏿 🏳️‍🌈 🇺",
    "lol lool lolol LOL lmaooo LMAO hahah haha! ha hahaha_ lolx xlol 💀💀 😭 lol_ ٣lol",
    "İstanbul ΣΊΣΥΦΟΣ ΟΔΥΣΣΕΥΣ straße STRASSE ſtraße Ǆemal ǅ",
    "see httpſ://evil.example/x and foo@bar.com, www.example.org! http://a.b/c?d=e zorbly x@y.z",
    "‘zorbly’ don’t can’t zorbly’s 'quoted' z a''b ''",
    " zorbly  zorbly zorbly￼  　",
    "fr FRFR brooo bruhhh ngl lowkeyy y'all sheeesh ong? frr. ight",
]
THEIR_EDGE_TEXTS = ["zorbly?", "LOL ok", "what is zorbly", "😂😂", "www.x.y lol", "ok"]


def weird_bodies():
    good = fixture.typedstream("hello there")
    head = good[:good.index(b"+") + 1]
    return [
        good.replace(b"NSString", b"NSMutableString"),
        head + bytes([50]) + b"short",                     # length runs past the end
        head + bytes([9]) + b"ab\xff\xc3(c\xed\xa0\x80",     # invalid UTF-8, surrogate
        head + bytes([8]) + b"\xf0\x9f\x98x\xc0\x80\xf4\x90",
        head + b"\x81\x05",                                # 0x81 with a short length field
        head + b"\x83\x01\x02",                            # unknown length tag
        b"garbage without the class name",
        b"NSString" + b"." * 40 + b"+\x03abc",             # '+' too far from the name
        b"",
        fixture.typedstream("é" * 90),               # 0x81 length, combining marks
    ]


def build_edge(base, out):
    """The base fixture plus rows that exercise the odd corners of the port."""
    shutil.copytree(base, out)
    tz = fixture.TZ
    db = sqlite3.connect(out / "chat.db")
    counter = [0]

    def handle(hid):
        row = db.execute("SELECT ROWID FROM handle WHERE id = ?", (hid,)).fetchone()
        if row:
            return row[0]
        return db.execute("INSERT INTO handle (id, service) VALUES (?, 'iMessage')", (hid,)).lastrowid

    def chat(ident, style=45, name="", members=()):
        row = db.execute("SELECT ROWID FROM chat WHERE chat_identifier = ?", (ident,)).fetchone()
        if row:
            return row[0]
        cid = db.execute("INSERT INTO chat (guid, style, chat_identifier, display_name) VALUES (?,?,?,?)",
                         ("edge;" + ident, style, ident, name)).lastrowid
        for m in members:
            db.execute("INSERT INTO chat_handle_join VALUES (?,?)", (cid, handle(m) if m else None))
        return cid

    def msg(cid, when, from_me, hid=0, text=None, body=None, date=None, **cols):
        counter[0] += 1
        guid = "EDGE-%06d" % counter[0]
        d = date if date is not None else apple_ns(when) + counter[0]
        cols.update(guid=guid, text=text, attributedBody=body, handle_id=hid, date=d, is_from_me=from_me)
        mid = db.execute("INSERT INTO message (%s) VALUES (%s)" % (",".join(cols), ",".join("?" * len(cols))),
                         list(cols.values())).lastrowid
        db.execute("INSERT INTO chat_message_join (chat_id, message_id, message_date) VALUES (?,?,?)",
                   (cid, mid, d))
        return guid

    maya_h, jordan_h = handle("+12155550101"), handle("+12155550102")
    maya, jordan = chat("+12155550101"), chat("+12155550102")

    # unicode, emoji, laughs, URLs and a signature word, sent 20 times (past the privacy guard)
    mine = []
    for i in range(20):
        day = datetime(2026, 5, 1, 13, 0, tzinfo=tz) + timedelta(days=i)
        for j, s in enumerate(MY_EDGE_TEXTS):
            body_only = (i + j) % 2 == 0
            mine.append(msg(maya, day + timedelta(minutes=j), 1, maya_h, text=None if body_only else s,
                            body=fixture.typedstream(s) if body_only or j % 3 == 0 else None))
        msg(maya, day + timedelta(minutes=30), 0, maya_h, text=THEIR_EDGE_TEXTS[i % len(THEIR_EDGE_TEXTS)])

    # attributedBody blobs that are odd or broken, and an empty text that falls back to the body
    for j, b in enumerate(weird_bodies()):
        msg(maya, datetime(2026, 6, 15, 9, j, tzinfo=tz), 1, maya_h, text=None, body=b)
    msg(maya, datetime(2026, 6, 15, 10, 0, tzinfo=tz), 1, maya_h, text="", body=fixture.typedstream("from body"))
    msg(maya, datetime(2026, 6, 15, 10, 1, tzinfo=tz), 0, maya_h, text=None,
        body=fixture.typedstream("long " * 14000))                       # 0x82 length

    # the longest message by code points, not by characters as displayed
    msg(jordan, datetime(2026, 8, 2, 22, 0, tzinfo=tz), 1, jordan_h, text="é" * 1100)
    msg(jordan, datetime(2026, 8, 2, 22, 5, tzinfo=tz), None, jordan_h, text="is_from_me is NULL")
    msg(jordan, datetime(2026, 8, 2, 22, 6, tzinfo=tz), 0, None, text="handle_id is NULL")

    # tapbacks: custom emoji (NULL, empty, real), removals, missing and odd target guids
    t0 = datetime(2026, 7, 1, 12, 0, tzinfo=tz)
    taps = [
        (2006, None, "p:0/" + mine[0]), (2006, "", "p:0/" + mine[1]), (2006, "🫠", "p:0/" + mine[2]),
        (3006, "🫠", "p:0/" + mine[2]), (2006, "🫠", "p:0/" + mine[3]), (2000, None, None),
        (2000, None, None), (2001, None, "bp:" + mine[4]), (2002, None, "p:0/NOT-IN-DB"),
        (2007, None, "p:0/" + mine[5]), (3000, None, "p:0/" + mine[6]), (2000, None, "p:0/" + mine[6]),
    ]
    for k, (typ, emoji, target) in enumerate(taps):
        msg(maya, t0 + timedelta(seconds=k), 1, maya_h, associated_message_type=typ,
            associated_message_guid=target, associated_message_emoji=emoji)
    for k in range(3):    # Maya hearts the same message three times: counts once
        msg(maya, t0 + timedelta(minutes=5, seconds=k), 0, maya_h, associated_message_type=2000,
            associated_message_guid="p:0/" + mine[7])

    # dates stored in seconds (very old databases): only all-time lookups see them
    msg(maya, None, 1, maya_h, text="old", date=250_000_000)
    msg(maya, None, 0, maya_h, text="old reply", date=250_000_100)

    # 2018: an unnamed group with more members than the name shows, and a chat with NULL style
    group = chat("edge-group", 43, "", ["+12155550101", "+12155550104", "+12155550107", "+12155550111",
                                       "+12155550105", "+12155550100", None])
    senders = [None, "+12155550104", "+12155550101", None, "+12155550108", "+12155550111"]
    for k in range(14):
        s = senders[k % len(senders)]
        msg(group, datetime(2018, 3, 3, 20, k, tzinfo=tz), 1 if s is None else 0, 0 if s is None else handle(s),
            text="group %d" % k)
    odd = chat("edge-null-style", None, "", ["+12155550110"])
    db.execute("UPDATE chat SET style = NULL WHERE ROWID = ?", (odd,))
    for k in range(6):
        msg(odd, datetime(2018, 3, 4, 9, k, tzinfo=tz), k % 2, handle("+12155550110"), text="null style %d" % k)
    db.commit()
    db.close()

    # a second AddressBook source that sorts first: a second "Maya" (the unknown friend, stored
    # with a 00 prefix) and a nickname-only card that takes over Ben's number
    ab = out / "AddressBook" / "Sources" / "00000000-EDGE" / "AddressBook-v22.abcddb"
    ab.parent.mkdir(parents=True)
    db = sqlite3.connect(ab)
    db.executescript(fixture.AB_SCHEMA)
    db.execute("INSERT INTO ZABCDRECORD VALUES (1, 22, 'Maya', 'lopez', NULL, NULL, NULL)")
    db.execute("INSERT INTO ZABCDPHONENUMBER (ZOWNER, ZFULLNUMBER) VALUES (1, '0012675554417')")
    db.execute("INSERT INTO ZABCDRECORD VALUES (2, 22, NULL, 'Ng', ' Bubbles ', NULL, NULL)")
    db.execute("INSERT INTO ZABCDPHONENUMBER (ZOWNER, ZFULLNUMBER) VALUES (2, '215.555.0113')")
    db.execute("INSERT INTO ZABCDRECORD VALUES (3, 22, NULL, NULL, NULL, 'Acme Dental', NULL)")
    db.execute("INSERT INTO ZABCDEMAILADDRESS (ZOWNER, ZADDRESS, ZADDRESSNORMALIZED) VALUES (3, ' LEO@Example.COM ', NULL)")
    db.commit()
    db.close()


# ----------------------------------------------------------------------------- the tests

def setUpModule():
    global TMP, BASE, OLD, BODY, EDGE
    if not HAVE_SWIFTC:
        return
    build_cli()
    TMP = tempfile.TemporaryDirectory()
    t = Path(TMP.name)
    BASE = fixture.build(t / "fake")
    OLD, BODY, EDGE = t / "old", t / "body", t / "edge"
    build_old_schema(BASE, OLD)
    build_body_only(BASE, BODY)
    build_edge(BASE, EDGE)


def tearDownModule():
    if HAVE_SWIFTC:
        TMP.cleanup()


@unittest.skipUnless(HAVE_SWIFTC, "swiftc not installed")
class StatsParityTests(unittest.TestCase):
    def check(self, fix, *args):
        py, sw = run_both(fix, *args)
        d = diff(py, sw)
        self.assertIsNone(d, "Swift differs from Python (%s): %s" % (" ".join(args), d))
        return py

    def test_default(self):
        py = self.check(BASE, "--now", NOW, "--tz", TZ)
        self.assertTrue(all(v["available"] for k, v in py.items() if k not in ("meta", "words", "twin")))

    def test_with_text(self):
        py = self.check(BASE, "--now", NOW, "--tz", TZ, "--with-text")
        self.assertTrue(py["words"]["available"])

    def test_other_years(self):
        for year in ("2025", "2024", "2021", "2019"):
            with self.subTest(year=year):
                self.check(BASE, "--now", NOW, "--tz", TZ, "--year", year, "--with-text")

    def test_other_time_zones(self):
        for tz in ("America/Los_Angeles", "Asia/Kolkata", "Australia/Lord_Howe", "Pacific/Chatham",
                   "Europe/London", "UTC"):
            with self.subTest(tz=tz):
                self.check(BASE, "--now", NOW, "--tz", tz, "--with-text")

    def test_other_nows(self):
        for now in ("2026-06-30T12:00:00", "2026-01-01T00:00:00", "2026-03-08T02:30:00",
                    "2026-11-01T01:30:00", "2026-12-07T21:14:00-08:00", "2026-02-28T23:59:59.999999"):
            with self.subTest(now=now):
                self.check(BASE, "--now", now, "--tz", TZ)

    def test_leap_day_and_empty_year(self):
        py = self.check(BASE, "--now", "2028-02-29T12:00:00", "--tz", TZ)
        self.assertFalse(py["totals"]["available"])

    def test_old_schema(self):
        self.check(OLD, "--now", NOW, "--tz", TZ)
        self.check(OLD, "--now", NOW, "--tz", TZ, "--with-text")

    def test_body_only_text(self):
        py = self.check(BODY, "--now", NOW, "--tz", TZ, "--with-text")
        self.assertEqual(py["intro"]["first_sent"]["text"], "HAPPY NEW YEAR 🎉🎉 where did you go")

    def test_edge_cases(self):
        py = self.check(EDGE, "--now", NOW, "--tz", TZ, "--with-text")
        self.assertEqual(py["words"]["longest"]["chars"], 2200)
        self.assertEqual(py["number_one"]["texting_since"], 2008)
        self.assertIn("Maya C.", [i["person"]["name"] for i in py["top_people"]["items"]])
        self.assertTrue({x["word"] for x in py["words"]["slang"]} >= {"fr", "bro", "bruh"}, py["words"]["slang"])
        self.check(EDGE, "--now", NOW, "--tz", TZ)
        self.check(EDGE, "--now", NOW, "--tz", "Asia/Kolkata", "--with-text")

    def test_edge_group_year(self):
        py = self.check(EDGE, "--now", NOW, "--tz", TZ, "--year", "2018", "--with-text")
        self.assertEqual(py["intro"]["first_sent"]["person"], "You, Maya, Priya +3")


@unittest.skipUnless(HAVE_SWIFTC, "swiftc not installed")
class HelperParityTests(unittest.TestCase):
    """The string and number helpers, on many generated inputs."""

    POOL = (list("abcdefghijklmnopqrstuvwxyz") + list("ABHLOSTW") + list("lolhamo") * 4
            + list(" '’@.:/_-+0123456789") + ["https://", "www.", "\t", "\n", " ", " ",
                                              " ", "　", "\u001c", "​", "￼"]
            + ["s", "ſ", "İ", "Σ", "ς", "ß", "Ǆ", "ǅ", "K", "Å", "é", "é", "٣", "²", "Ⅻ", "一"]
            + ["😂", "😭", "💀", "❤", "️", "‍", "👩", "💻", "🏽", "🇺", "🇸", "‼", "⭐",
               "⌚", "☀", "➿", "🫠", "🫶", "🏳", "🌈", "©"])

    def gen(self, r, n):
        return "".join(r.choice(self.POOL) for _ in range(n))

    def eval_swift(self, items):
        path = Path(TMP.name) / "eval.json"
        path.write_text(json.dumps(items), encoding="utf-8")
        res = subprocess.run([str(CLI), "--eval", str(path)], capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, res.stderr)
        return json.loads(res.stdout)

    def compare(self, items, expected):
        got = self.eval_swift(items)
        self.assertEqual(len(got), len(expected))
        for (fn, arg), e, g in zip(items, expected, got):
            self.assertEqual(g, e, "%s(%r)" % (fn, arg))

    def test_text_functions(self):
        r = random.Random(7)
        samples = [self.gen(r, r.randint(0, 40)) for _ in range(1500)] + MY_EDGE_TEXTS + THEIR_EDGE_TEXTS + [
            "lol", "lolol", "lolo", "loool lol", "lmao", "lmaoooo!", "lmaox", "haha", "hahah", "hah",
            "haha_", "_haha", "ha ha", "httpſ://x", "https://", "http://x", "a@b.c", "@b.c", "a@.c", "a@b.",
            "www.", "www.x", "xwww.y", "mailto:me@host.org/path", "ΣΑΣ Σ σΣ AΣ ΑΣ.", "İİ", "'tis rock'n'roll'",
        ]
        items, expected = [], []
        for s in samples:
            w = text_stats.WordStats(set())
            w.add(s, True)
            for fn, val in (("tokens", text_stats.tokens(text_stats.clean(s))),
                            ("emoji", text_stats.EMOJI_RE.findall(s)),
                            ("laughs", w.laugh_counts()),
                            ("clean", text_stats.clean(s)),
                            ("lower", s.lower()), ("upper", s.upper()), ("strip", s.strip())):
                items.append([fn, s])
                expected.append(val)
        self.compare(items, expected)

    def test_handle_functions(self):
        r = random.Random(11)
        pool = list("0123456789") * 3 + list("+ ()-.@aZ_") + ["00", "+1", "٣", "²", " ", "\t", "é", "ſ", "K"]
        samples = ["".join(r.choice(pool) for _ in range(r.randint(0, 16))) for _ in range(1500)] + [
            "+12155550101", "(215) 555-0109", "1 215 555 0109", "+44 20 7946 0958", "0044 20 7946 0958",
            "00123", "72975", "USPS", "+123456", "+1234567", "a@b.com", " Maya.Chen@Example.com ", "",
            "١٢٣٤٥٦٧٨٩٠", "²³", "+٣٣٣", "Bank-Alerts", "12-34", "123 ",
        ]
        items, expected = [], []
        for s in samples:
            for fn, val in (("normalize_phone", normalize_phone(s)), ("normalize_handle", normalize_handle(s)),
                            ("is_short_code", is_short_code(s)), ("mask", metrics.mask(s))):
                items.append([fn, s])
                expected.append(val)
        self.compare(items, expected)

    def test_attributed_body_decoder(self):
        r = random.Random(3)
        blobs = list(weird_bodies())
        for _ in range(400):
            b = bytearray(fixture.typedstream(self.gen(r, r.randint(1, 60))))
            k = r.randrange(4)
            if k == 0:
                del b[r.randrange(len(b)):]
            elif k == 1:
                for _ in range(r.randint(1, 4)):
                    b[r.randrange(len(b))] = r.randrange(256)
            elif k == 2:
                b = bytearray(r.randrange(256) for _ in range(r.randint(0, 50))) + b
            blobs.append(bytes(b))
        items = [["decode", b.hex()] for b in blobs]
        self.compare(items, [text_stats.decode_attributed_body(b) for b in blobs])

    def test_number_functions(self):
        r = random.Random(5)
        xs = [r.uniform(0, 200) for _ in range(2000)] + [r.randint(0, 4000) / 8 for _ in range(500)]
        xs += [0.125, 0.375, 2.675, 1.005, 0.05, 0.15, 0.25, 2.5, 3.5, -2.5, 1e-7, 123456789.125, 1e16, 1e17,
               0.0001, 0.00001, 33.33333333333333]
        items, expected = [], []
        for x in xs:
            for fn, val in (("round0", round(x)), ("round1", repr(round(x, 1))), ("round2", repr(round(x, 2))),
                            ("repr", repr(x))):
                items.append([fn, repr(x)])
                expected.append(val)
        for _ in range(500):
            ns = r.randint(-10 ** 18, 10 ** 18)
            items.append(["ns_to_unix", str(ns)])
            expected.append(repr(ns / 10 ** 9 + 978307200))
            a, b = r.uniform(0, 1e9), 365.25 * 86400
            items.append(["floordiv", "%r %r" % (a, b)])
            expected.append(repr(a // b))
        self.compare(items, expected)


@unittest.skipUnless(HAVE_SWIFTC, "swiftc not installed")
class SwiftSafetyTests(unittest.TestCase):
    def test_cannot_open_exits_2(self):
        res = subprocess.run([str(CLI), "--db", str(Path(TMP.name) / "missing" / "chat.db"),
                              "--contacts-dir", str(BASE / "AddressBook"), "--now", NOW, "--tz", TZ,
                              "--out", str(Path(TMP.name) / "never.json")], capture_output=True, text=True)
        self.assertEqual(res.returncode, 2)
        self.assertIn("Full Disk Access", res.stderr)
        self.assertFalse((Path(TMP.name) / "never.json").exists())

    def test_contact_photos(self):
        # The app passes a photo encoder; the CLI's --photos-raw stands in for it here.
        r = subprocess.run([str(CLI), "--db", str(BASE / "chat.db"), "--contacts-dir", str(BASE / "AddressBook"),
                            "--now", NOW, "--tz", TZ, "--photos-raw"], check=True, capture_output=True)
        doc = json.loads(r.stdout)
        photos = doc["photos"]
        names = {}
        def walk(o):
            if isinstance(o, dict):
                if "id" in o and "name" in o:
                    names[o["id"]] = o["name"]
                for v in o.values():
                    walk(v)
            elif isinstance(o, list):
                for v in o:
                    walk(v)
        walk(doc)
        by_name = {names.get(k, k): v for k, v in photos.items()}
        png = "89504e47"
        self.assertTrue(by_name["self"].endswith(png))     # inline, behind the 0x01 byte
        self.assertTrue(by_name["Maya"].endswith(png))     # inline
        self.assertTrue(by_name["Jordan"].endswith(png))   # external file, 0x02 + UUID
        self.assertTrue(by_name["Priya"].endswith(png))    # legacy Images/<unique id>
        self.assertNotIn("Mom", by_name)                    # no photo: initials
        self.assertTrue(set(photos) - {"self"} <= set(names))   # only people the story shows
        # Without an encoder the output has no photos at all (and matches the Python).
        plain = subprocess.run([str(CLI), "--db", str(BASE / "chat.db"), "--contacts-dir", str(BASE / "AddressBook"),
                                "--now", NOW, "--tz", TZ], check=True, capture_output=True)
        self.assertNotIn("photos", json.loads(plain.stdout))

    def test_output_is_private(self):
        out = Path(TMP.name) / "private.json"
        subprocess.run([str(CLI), "--db", str(BASE / "chat.db"), "--contacts-dir", str(BASE / "AddressBook"),
                        "--now", NOW, "--tz", TZ, "--out", str(out)], check=True, capture_output=True)
        self.assertEqual(stat.S_IMODE(os.stat(out).st_mode), 0o600)

    def test_source_is_read_only_and_offline(self):
        files = sorted(p for d in SWIFT_DIRS for p in d.glob("*.swift"))
        self.assertGreaterEqual(len(files), 8)
        src = "\n".join(p.read_text() for p in files)
        imports = set(re.findall(r"^\s*import\s+(\w+)", src, re.M))
        self.assertLessEqual(imports, {"Foundation", "SQLite3"})
        for bad in ("URLSession", "URLRequest", "NSURLConnection", "CFNetwork", "CFSocket", "CFStream",
                    "NWConnection", "socket(", "connect(", "getaddrinfo", "Process(", "posix_spawn",
                    "sqlite3_exec", "SQLITE_OPEN_READWRITE", "SQLITE_OPEN_CREATE"):
            self.assertNotIn(bad, src, bad)
        self.assertIsNone(re.search(r"\b(INSERT|UPDATE|DELETE|DROP|ATTACH|REPLACE\s+INTO|CREATE|ALTER|VACUUM)\b", src))
        self.assertIn("SQLITE_OPEN_READONLY", src)
        self.assertIn("?mode=ro", src)
        self.assertIn("PRAGMA query_only = ON", src)


if __name__ == "__main__":
    unittest.main()
