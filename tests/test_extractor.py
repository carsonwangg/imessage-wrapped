"""Tests for the extractor, run against the fake fixture only.

  /usr/bin/python3 -I -B -m unittest discover -s tests -v
"""
import ast
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
EXTRACTOR = ROOT / "extractor"
sys.path.insert(0, str(EXTRACTOR))
sys.path.insert(0, str(ROOT / "fixtures"))

import make_fake_chatdb as fixture  # noqa: E402
import metrics  # noqa: E402
import personas  # noqa: E402
import queries  # noqa: E402
import text_stats  # noqa: E402
import wrapped  # noqa: E402
from contacts import Contacts, is_short_code, normalize_phone  # noqa: E402

NOW = "2026-12-07T21:14:00"
TZ = "America/New_York"
SECTIONS = ["intro", "totals", "top_people", "number_one", "groups", "clock", "topography",
            "replies", "starts", "tapbacks", "persona", "twin", "time_machine", "attachments", "words"]


def run_cli(*extra):
    cmd = ["/usr/bin/python3", "-I", "-B", str(EXTRACTOR / "wrapped.py"),
           "--db", str(FIX / "chat.db"), "--contacts-dir", str(FIX / "AddressBook"),
           "--now", NOW, "--tz", TZ, *extra]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise AssertionError("extractor failed:\n" + res.stderr)
    return res


def person_refs(obj):
    """Every person ref anywhere in the output."""
    if isinstance(obj, dict):
        if {"id", "name", "initials", "known", "hue"} <= set(obj):
            yield obj
        for v in obj.values():
            yield from person_refs(v)
    elif isinstance(obj, list):
        for v in obj:
            yield from person_refs(v)


def resolve(stats, path):
    cur = stats
    for part in path.split("."):
        if not isinstance(cur, dict) or part not in cur:
            raise KeyError(path)
        cur = cur[part]
    return cur


def setUpModule():
    global TMP, FIX, META, TEXT, META_PATH, TEXT_PATH, HTML_PATH
    TMP = tempfile.TemporaryDirectory()
    FIX = fixture.build(Path(TMP.name) / "fake")
    META_PATH = Path(TMP.name) / "stats.json"
    TEXT_PATH = Path(TMP.name) / "stats.text.json"
    HTML_PATH = Path(TMP.name) / "wrapped.html"
    run_cli("--out", str(META_PATH), "--inject", str(EXTRACTOR / "placeholder_template.html"),
            "--html-out", str(HTML_PATH))
    run_cli("--with-text", "--out", str(TEXT_PATH))
    META = json.loads(META_PATH.read_text())
    TEXT = json.loads(TEXT_PATH.read_text())


def tearDownModule():
    TMP.cleanup()


class StructureTests(unittest.TestCase):
    def test_sections_in_order(self):
        self.assertEqual(list(TEXT), ["meta"] + SECTIONS)
        for s in SECTIONS:
            self.assertIn("available", TEXT[s], s)
        self.assertTrue(all(TEXT[s]["available"] for s in SECTIONS), "fixture should fill every section")

    def test_every_spec_field_present(self):
        spec = (ROOT / "METRICS.md").read_text()
        paths = set(re.findall(r"^\| `([a-z_]+(?:\.[a-z_0-9\[\]]+)+)`", spec, re.M))
        checked = 0
        for p in sorted(paths):
            p = re.sub(r"\[\d*\]", "", p)
            if p.startswith(("streak.", "biggest_day.")):
                p = "number_one." + p
            if not TEXT.get(p.split(".")[0], {}).get("available"):
                continue
            resolve(TEXT, p)
            checked += 1
        self.assertGreater(checked, 50)
        item_fields = {"rank", "person", "exchanged", "sent", "received", "share_pct", "top_hour"}
        for item in TEXT["top_people"]["items"]:
            self.assertEqual(set(item), item_fields)
        self.assertEqual(set(TEXT["meta"]), {"schema", "year", "window_start", "window_end", "timezone",
                                             "text_mode", "owner_name", "earliest_in_window"})

    def test_metadata_mode_has_no_text(self):
        self.assertFalse(META["meta"]["text_mode"])
        self.assertEqual(META["words"], {"available": False})
        self.assertNotIn("text", META["intro"]["first_sent"])

    def test_person_refs_shape(self):
        refs = list(person_refs(TEXT))
        self.assertTrue(refs)
        by_id = {}
        for r in refs:
            self.assertRegex(r["id"], r"^p_\d{2,}$")
            self.assertEqual(r["hue"], int(r["id"][2:]) * 137 % 360)
            by_id.setdefault(r["id"], r)
            self.assertEqual(by_id[r["id"]], r, "same id must always be the same person")


class InvariantTests(unittest.TestCase):
    def test_totals_add_up(self):
        t = TEXT["totals"]
        self.assertEqual(t["sent"] + t["received"], t["total"])
        self.assertEqual(t["total"], sum(TEXT["clock"]["hours"]))
        self.assertEqual(t["total"], sum(TEXT["topography"]["grid"]))
        self.assertEqual(t["total"], sum(map(sum, TEXT["clock"]["week_hour"])))
        self.assertEqual(len(TEXT["topography"]["grid"]), 366 * 24)

    def test_same_numbers_in_both_modes(self):
        for s in SECTIONS[:-1]:
            if s == "twin":       # the twin compares writing style, so it needs text mode
                continue
            a, b = dict(META[s]), dict(TEXT[s])
            if s == "intro":
                b["first_sent"] = {k: v for k, v in b["first_sent"].items() if k != "text"}
            self.assertEqual(a, b, s)

    def test_top_people_sorted_and_counted(self):
        items = TEXT["top_people"]["items"]
        self.assertEqual([i["rank"] for i in items], list(range(1, len(items) + 1)))
        self.assertEqual([i["exchanged"] for i in items], sorted((i["exchanged"] for i in items), reverse=True))
        for i in items:
            self.assertEqual(i["sent"] + i["received"], i["exchanged"])
            self.assertGreaterEqual(i["exchanged"], 50)

    def test_number_one_merges_phone_and_email(self):
        """Maya texts from a phone number and an email; both count toward one person."""
        top = TEXT["top_people"]["items"][0]
        self.assertEqual(top["person"]["name"], "Maya")
        tz = ZoneInfo(TZ)
        s = queries.unix_to_apple_ns(datetime(2026, 1, 1, tzinfo=tz).timestamp())
        e = queries.unix_to_apple_ns(datetime.fromisoformat(NOW).replace(tzinfo=tz).timestamp())
        db = sqlite3.connect(FIX / "chat.db")
        n = db.execute("""
            SELECT COUNT(DISTINCT m.ROWID) FROM message m
            JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
            JOIN chat c ON c.ROWID = cmj.chat_id
            WHERE c.style = 45 AND c.chat_identifier IN ('+12155550101', 'maya.chen@example.com')
              AND m.associated_message_type = 0 AND m.item_type = 0 AND m.date_retracted = 0
              AND m.date >= ? AND m.date < ?""", (s, e)).fetchone()[0]
        self.assertEqual(top["exchanged"], n)
        self.assertEqual(TEXT["number_one"]["texting_since"], 2019)

    def test_type_matches_its_inputs(self):
        p = TEXT["persona"]
        self.assertEqual(p["texts_first_pct"], TEXT["starts"]["your_pct"])
        self.assertEqual(p["reply_median_sec"], TEXT["replies"]["your_median_sec"])
        self.assertEqual(p["type"], personas.texting_type(p["texts_first_pct"], p["reply_median_sec"]))
        self.assertLessEqual(len(p["badges"]), 3)

    def test_twin_is_not_number_one(self):
        self.assertNotEqual(TEXT["twin"]["person"]["id"], TEXT["top_people"]["items"][0]["person"]["id"])

    def test_time_machine(self):
        new = [r["name"] for r in TEXT["time_machine"]["new_in_top10"]]
        self.assertIn("Priya", new)
        self.assertNotIn("Jordan", new)
        self.assertNotIn("faded", TEXT["time_machine"])

    def test_earlier_now_shrinks_window(self):
        out = Path(TMP.name) / "june.json"
        subprocess.run(["/usr/bin/python3", "-I", "-B", str(EXTRACTOR / "wrapped.py"),
                        "--db", str(FIX / "chat.db"), "--contacts-dir", str(FIX / "AddressBook"),
                        "--now", "2026-06-30T12:00:00", "--tz", TZ, "--out", str(out)], check=True,
                       capture_output=True)
        june = json.loads(out.read_text())
        self.assertLess(june["totals"]["total"], TEXT["totals"]["total"])
        self.assertTrue(june["meta"]["window_end"].startswith("2026-06-30T12:00:00"))
        self.assertEqual(sum(june["topography"]["grid"][(182 * 24):]), 0)


class PrivacyTests(unittest.TestCase):
    def test_excluded_handles_never_ranked(self):
        names = {r["name"] for r in person_refs(TEXT)}
        for bad in ("0123", "2975", "2665"):      # spammer, 2FA short codes
            self.assertFalse(any(n.endswith(bad) for n in names), bad)
        self.assertNotIn("Alex", names)           # yourself
        self.assertFalse(any("•" in n for n in names))   # numbers not in your contacts are never named

    def test_no_raw_identifiers_or_text_leak(self):
        blob = TEXT_PATH.read_text()
        for bad in ("hematology", "http", "example.com", "@", "+1215", "2155550", "verification",
                    "gift card", "Library/Messages", "IMG.", "note to self"):
            self.assertNotIn(bad, blob, bad)

    def test_text_mode_privacy_guard(self):
        w = TEXT["words"]
        self.assertTrue(w["slang"])
        for x in w["slang"]:
            self.assertGreaterEqual(x["count"], text_stats.MIN_COUNT)
            self.assertIn(x["word"], text_stats.SLANG.values())
        for e in w["top_emoji"]:
            self.assertGreaterEqual(e["count"], text_stats.MIN_COUNT)
        self.assertEqual(set(w["longest"]), {"chars", "person", "date"})

    def test_short_codes_and_phones(self):
        self.assertTrue(is_short_code("72975"))
        self.assertTrue(is_short_code("USPS"))
        self.assertFalse(is_short_code("+12155550101"))
        self.assertFalse(is_short_code("a@b.com"))
        self.assertEqual(normalize_phone("(215) 555-0109"), "+12155550109")
        self.assertEqual(normalize_phone("1 215 555 0109"), "+12155550109")
        self.assertEqual(normalize_phone("+44 20 7946 0958"), "+442079460958")
        c = Contacts.load(FIX / "AddressBook")
        self.assertIsNotNone(c.lookup("+12155550109"))      # stored as "(215) 555-0109"
        self.assertTrue(c.is_me("alex.me@example.com"))
        self.assertEqual(c.owner_first_name(), "Alex")


class DecoderTests(unittest.TestCase):
    def test_roundtrip(self):
        for s in ["hi", "HAPPY NEW YEAR 🎉🎉", "é" * 70, "x" * 200, "long " * 14000, ""]:
            if s:
                self.assertEqual(text_stats.decode_attributed_body(fixture.typedstream(s)), s)
        self.assertIsNone(text_stats.decode_attributed_body(None))
        self.assertIsNone(text_stats.decode_attributed_body(b"garbage"))

    def test_body_only_rows_are_decoded(self):
        db = sqlite3.connect(FIX / "chat.db")
        n = db.execute("SELECT COUNT(*) FROM message WHERE text IS NULL AND attributedBody IS NOT NULL"
                       " AND associated_message_type = 0").fetchone()[0]
        self.assertGreater(n, 1000)
        # The first text of the year exists only as attributedBody in the fixture.
        self.assertEqual(TEXT["intro"]["first_sent"]["text"], "HAPPY NEW YEAR 🎉🎉 where did you go")


class TapbackTests(unittest.TestCase):
    def test_netting(self):
        ev = [
            (2000, None, "me", 1, 0),            # love, kept
            (2003, None, "me", 2, 0),            # laugh then removed
            (3003, None, "me", 2, 0),
            (2001, None, "me", 3, 0),            # like, removed, re-added
            (3001, None, "me", 3, 0),
            (2001, None, "me", 3, 0),
            (3004, None, "me", 4, 0),            # removal of something before the window
            (2000, None, "me", 5, 0),            # duplicate add counts once
            (2000, None, "me", 5, 0),
            (2006, "🔥", "me", 6, 0),            # custom emoji kept per emoji
            (2006, "🫶", "me", 6, 0),
            (2000, None, "c:0:5", 7, 1),         # someone hearts my message
        ]
        got = sorted(metrics.net_tapbacks(ev), key=str)
        self.assertEqual(len([g for g in got if g[2] == "me"]), 5)
        self.assertIn((0, None, "c:0:5", 1), got)

    def test_totals_reflect_removals(self):
        tb = TEXT["tapbacks"]
        self.assertEqual(sum(tb["by_type_sent"].values()), tb["sent_total"])
        self.assertEqual(tb["by_type_sent"]["2004"], tb["emphasized_sent"])
        db = sqlite3.connect(FIX / "chat.db")
        raw_adds = db.execute("SELECT COUNT(*) FROM message WHERE is_from_me = 1 AND "
                              "associated_message_type BETWEEN 2000 AND 2006 AND date >= ?",
                              (queries.unix_to_apple_ns(datetime(2026, 1, 1, tzinfo=ZoneInfo(TZ)).timestamp()),)
                              ).fetchone()[0]
        self.assertLess(tb["sent_total"], raw_adds, "removals should be netted out")


class SafetyTests(unittest.TestCase):
    def test_source_has_no_writes_or_network(self):
        # Uppercase anywhere in the source, any case inside string literals (where SQL lives).
        # (Plain-case words in code, like Counter.update(), are fine.)
        words = r"\b(INSERT|UPDATE|DELETE|DROP|ATTACH|REPLACE\s+INTO|CREATE|ALTER|VACUUM)\b"
        banned_sql = re.compile(words)
        banned_in_strings = re.compile(words, re.I)
        banned_mods = {"socket", "urllib", "http", "ssl", "ftplib", "smtplib", "requests", "subprocess",
                       "asyncio", "telnetlib", "xmlrpc", "webbrowser", "ctypes"}
        files = sorted(EXTRACTOR.glob("*.py"))
        self.assertGreaterEqual(len(files), 6)
        for f in files:
            src = f.read_text()
            self.assertIsNone(banned_sql.search(src), "%s: %s" % (f.name, banned_sql.search(src)))
            for node in ast.walk(ast.parse(src)):
                if isinstance(node, ast.Constant) and isinstance(node.value, str):
                    hit = banned_in_strings.search(node.value)
                    self.assertIsNone(hit, "%s string literal: %s" % (f.name, hit))
                names = []
                if isinstance(node, ast.Import):
                    names = [a.name for a in node.names]
                elif isinstance(node, ast.ImportFrom):
                    names = [node.module or ""]
                for n in names:
                    self.assertNotIn(n.split(".")[0], banned_mods, "%s imports %s" % (f.name, n))

    def test_connection_is_read_only(self):
        conn = queries.open_ro(FIX / "chat.db")
        with self.assertRaises(sqlite3.OperationalError):
            conn.execute("CREATE TABLE t (x)")
        conn.close()

    def test_outputs_are_private(self):
        for p in (META_PATH, TEXT_PATH, HTML_PATH):
            self.assertEqual(stat.S_IMODE(os.stat(p).st_mode), 0o600, p.name)

    def test_injected_html(self):
        html = HTML_PATH.read_text()
        m = re.search(r'<script id="wrapped-data" type="application/json">(.*?)</script>', html, re.S)
        self.assertIsNotNone(m)
        self.assertEqual(json.loads(m.group(1)), META)
        self.assertIn("connect-src 'none'", html)
        self.assertNotIn("http", html.replace('http-equiv', ''))

    def test_inject_escapes_script_breakouts(self):
        evil = {"name": "</script><script>alert(1)</script><!--", "x": "a & b  "}
        html = wrapped.inject(wrapped.PLACEHOLDER, evil)
        self.assertEqual(html.count("</script>"), 1)
        self.assertNotIn("<!--", html)
        body = html[len('<script id="wrapped-data" type="application/json">'):-len("</script>")]
        self.assertEqual(json.loads(body), evil)


if __name__ == "__main__":
    unittest.main()
