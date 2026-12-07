"""iMessage Wrapped extractor.

Reads ~/Library/Messages/chat.db and your AddressBook read-only, works out the totals
described in METRICS.md, and writes them as JSON (--out) or into the HTML template
(--inject/--html-out). Standard library only; makes no network connections.

  /usr/bin/python3 -I -B extractor/wrapped.py --out stats.json
  /usr/bin/python3 -I -B extractor/wrapped.py --inject template.html --html-out wrapped-2026.html
"""
import argparse
import json
import os
import sqlite3
import sys
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

# -I (isolated mode) leaves the script's own folder off sys.path; add just that folder.
sys.path.insert(0, str(Path(__file__).resolve().parent))

import metrics  # noqa: E402
import queries  # noqa: E402
from contacts import Contacts  # noqa: E402

PLACEHOLDER = '<script id="wrapped-data" type="application/json"></script>'
DEFAULT_DB = "~/Library/Messages/chat.db"
DEFAULT_CONTACTS = "~/Library/Application Support/AddressBook"

FDA_HELP = """\
Couldn't open the Messages database ({path}).

macOS only lets apps read it with Full Disk Access. To allow it for this run:
  System Settings > Privacy & Security > Full Disk Access > turn on your terminal app,
  then quit and reopen the terminal and run this again.
Switch it back off when you're done.
"""


def system_tz():
    """(tzinfo, name) for this Mac's time zone."""
    try:
        target = os.path.realpath("/etc/localtime")
        if "zoneinfo/" in target:
            name = target.split("zoneinfo/", 1)[1]
            return ZoneInfo(name), name
    except (OSError, KeyError, ValueError):
        pass
    tz = datetime.now().astimezone().tzinfo
    return tz, str(tz)


def write_private(path, text):
    """Write a file only you can read (mode 0600)."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            fd = None
            f.write(text)
    finally:
        if fd is not None:
            os.close(fd)


def inject(template, stats):
    """Put the stats into the template's data <script>, escaped so nothing in the
    data can end the script tag or be read as HTML."""
    if template.count(PLACEHOLDER) != 1:
        raise ValueError("template must contain exactly one %s" % PLACEHOLDER)
    data = json.dumps(stats, ensure_ascii=False, separators=(",", ":"))
    data = (data.replace("&", "\\u0026").replace("<", "\\u003c").replace(">", "\\u003e")
            .replace("\u2028", "\\u2028").replace("\u2029", "\\u2029"))
    return template.replace(PLACEHOLDER, PLACEHOLDER.replace("></script>", ">" + data + "</script>"))


def parse_args(argv):
    ap = argparse.ArgumentParser(description="Make your iMessage Wrapped stats, locally.")
    ap.add_argument("--year", type=int, help="year to wrap (default: this year)")
    ap.add_argument("--with-text", action="store_true",
                    help="also compute word and emoji stats (text is read in memory, only totals kept)")
    ap.add_argument("--db", default=DEFAULT_DB, help="path to chat.db")
    ap.add_argument("--contacts-dir", default=DEFAULT_CONTACTS, help="AddressBook folder")
    ap.add_argument("--out", help="write stats.json here")
    ap.add_argument("--inject", metavar="TEMPLATE", help="HTML template with the data placeholder")
    ap.add_argument("--html-out", help="write the finished HTML here")
    ap.add_argument("--now", help="pretend it's this ISO time (for tests)")
    ap.add_argument("--tz", help="IANA time zone (default: this Mac's)")
    args = ap.parse_args(argv)
    if bool(args.inject) != bool(args.html_out):
        ap.error("--inject and --html-out go together")
    if not args.out and not args.html_out:
        ap.error("nothing to write: give --out and/or --inject/--html-out")
    return args


def main(argv=None):
    args = parse_args(argv)
    if args.tz:
        tz, tz_name = ZoneInfo(args.tz), args.tz
    else:
        tz, tz_name = system_tz()
    if args.now:
        now = datetime.fromisoformat(args.now)
        now = now.replace(tzinfo=tz) if now.tzinfo is None else now.astimezone(tz)
    else:
        now = datetime.now(tz)
    year = args.year or now.year

    db_path = Path(args.db).expanduser()
    try:
        conn = queries.open_ro(db_path)
    except sqlite3.OperationalError:
        sys.stderr.write(FDA_HELP.format(path=db_path))
        return 2
    try:
        contacts = Contacts.load(args.contacts_dir)
        stats = metrics.compute(conn, contacts, year=year, now=now, tz=tz, tz_name=tz_name,
                                with_text=args.with_text)
    finally:
        conn.close()

    if args.out:
        write_private(args.out, json.dumps(stats, ensure_ascii=False, indent=1) + "\n")
    if args.html_out:
        template = Path(args.inject).read_text(encoding="utf-8")
        write_private(args.html_out, inject(template, stats))
    t = stats["totals"]
    print("Done: %s messages counted for %d%s." % (
        format(t.get("total", 0), ","), year, " (with word stats)" if args.with_text else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
