"""Read-only SQL against chat.db.

Every query here is a SELECT. The connection is opened with mode=ro and query_only,
so nothing in this program can change the Messages database.
"""
import sqlite3

APPLE_EPOCH = 978307200
NS = 1_000_000_000

# Old databases stored seconds instead of nanoseconds; normalise both to ns. Used only for
# all-time lookups: window filters compare the raw column so SQLite can use its date index
# (any row from the seconds era is years before any window we look at).
DATE_NS = "(CASE WHEN m.date > 100000000000000 THEN m.date ELSE m.date * 1000000000 END)"


def open_ro(path):
    """Open an SQLite file strictly read-only. Raises sqlite3.OperationalError if the
    file can't be opened (for chat.db that usually means no Full Disk Access)."""
    p = str(path).replace("%", "%25").replace("?", "%3F").replace("#", "%23")
    conn = sqlite3.connect("file:%s?mode=ro" % p, uri=True)
    conn.execute("PRAGMA query_only = ON")
    conn.execute("SELECT 1 FROM sqlite_master LIMIT 1").fetchall()   # fail fast
    return conn


def unix_to_apple_ns(ts):
    return int((ts - APPLE_EPOCH) * NS)


def apple_ns_to_unix(ns):
    return ns / NS + APPLE_EPOCH


def columns(conn, table):
    return {row[1] for row in conn.execute("PRAGMA table_info(%s)" % table)}


class Schema:
    """Column availability differs across macOS versions; fall back to neutral values."""

    def __init__(self, conn):
        cols = columns(conn, "message")
        self.retracted = "COALESCE(m.date_retracted, 0)" if "date_retracted" in cols else "0"
        self.emoji = "m.associated_message_emoji" if "associated_message_emoji" in cols else "NULL"
        self.item_type = "COALESCE(m.item_type, 0)" if "item_type" in cols else "0"
        self.audio = "COALESCE(m.is_audio_message, 0)" if "is_audio_message" in cols else "0"
        self.balloon = "m.balloon_bundle_id" if "balloon_bundle_id" in cols else "NULL"
        self.body = "m.attributedBody" if "attributedBody" in cols else "NULL"
        att_cols = columns(conn, "attachment")
        self.sticker = "COALESCE(a.is_sticker, 0)" if "is_sticker" in att_cols else "0"

    def normal(self):
        """WHERE fragment: a real message (not a tapback, not a group event, not unsent)."""
        return ("COALESCE(m.associated_message_type, 0) = 0 AND %s = 0 AND %s = 0"
                % (self.item_type, self.retracted))


def handles(conn):
    return {rowid: hid for rowid, hid in conn.execute("SELECT ROWID, id FROM handle")}


def chats(conn):
    """chat ROWID -> (style, display_name, chat_identifier)"""
    return {row[0]: (row[1], row[2] or "", row[3] or "")
            for row in conn.execute("SELECT ROWID, style, display_name, chat_identifier FROM chat")}


def chat_members(conn):
    out = {}
    for chat_id, handle_id in conn.execute(
            "SELECT chat_id, handle_id FROM chat_handle_join ORDER BY chat_id, ROWID"):
        out.setdefault(chat_id, []).append(handle_id)
    return out


def messages(conn, schema, start_ns, end_ns):
    """Slim metadata rows for every counted message in [start, end):
    (rowid, date_ns, is_from_me, handle_id, chat_id, is_audio, balloon_bundle_id).
    No text, no GUIDs."""
    sql = """
        SELECT * FROM (
            SELECT m.ROWID AS id, m.date AS d, m.is_from_me, m.handle_id,
                   (SELECT MIN(cmj.chat_id) FROM chat_message_join cmj
                     WHERE cmj.message_id = m.ROWID) AS chat_id,
                   %(audio)s, %(balloon)s
            FROM message m
            WHERE m.date >= ? AND m.date < ? AND %(normal)s)
        WHERE chat_id IS NOT NULL
        ORDER BY d, id
    """ % dict(audio=schema.audio, balloon=schema.balloon, normal=schema.normal())
    return conn.execute(sql, (start_ns, end_ns)).fetchall()


def earliest_per_chat(conn, schema):
    """chat_id -> earliest counted message (ns), over all time."""
    sql = """
        SELECT cmj.chat_id, MIN(%(d)s)
        FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
        WHERE %(normal)s GROUP BY cmj.chat_id
    """ % dict(d=DATE_NS, normal=schema.normal())
    return dict(conn.execute(sql).fetchall())


def tapbacks(conn, schema, start_ns, end_ns):
    """(type, emoji, is_from_me, handle_id, chat_id, target_key, target_is_from_me)
    target_key is the reacted-to message's ROWID (or the raw guid if it isn't in the DB);
    it is used only for netting removals and never leaves this program."""
    target_guid = """CASE
        WHEN instr(m.associated_message_guid, '/') > 0
            THEN substr(m.associated_message_guid, instr(m.associated_message_guid, '/') + 1)
        WHEN instr(m.associated_message_guid, ':') > 0
            THEN substr(m.associated_message_guid, instr(m.associated_message_guid, ':') + 1)
        ELSE m.associated_message_guid END"""
    sql = """
        SELECT x.typ, x.emoji, x.is_from_me, x.handle_id, x.chat_id, COALESCE(t.ROWID, x.tg), t.is_from_me
        FROM (
            SELECT m.ROWID AS id, m.date AS d, m.associated_message_type AS typ, %(emoji)s AS emoji,
                   m.is_from_me, m.handle_id, %(tg)s AS tg,
                   (SELECT MIN(cmj.chat_id) FROM chat_message_join cmj
                     WHERE cmj.message_id = m.ROWID) AS chat_id
            FROM message m
            WHERE m.date >= ? AND m.date < ?
              AND m.associated_message_type BETWEEN 2000 AND 3006 AND %(retracted)s = 0) x
        LEFT JOIN message t ON t.guid = x.tg
        WHERE x.chat_id IS NOT NULL
        ORDER BY x.d, x.id
    """ % dict(emoji=schema.emoji, tg=target_guid, retracted=schema.retracted)
    return conn.execute(sql, (start_ns, end_ns)).fetchall()


def attachment_counts(conn, schema, start_ns, end_ns):
    """(is_from_me, handle_id, photos, videos) aggregated in SQL."""
    sql = """
        SELECT m.is_from_me, m.handle_id,
               SUM(CASE WHEN a.mime_type LIKE 'image/%%' AND %(sticker)s = 0 THEN 1 ELSE 0 END),
               SUM(CASE WHEN a.mime_type LIKE 'video/%%' THEN 1 ELSE 0 END)
        FROM message m
        JOIN message_attachment_join maj ON maj.message_id = m.ROWID
        JOIN attachment a ON a.ROWID = maj.attachment_id
        WHERE m.date >= ? AND m.date < ? AND %(normal)s
          AND EXISTS (SELECT 1 FROM chat_message_join cmj WHERE cmj.message_id = m.ROWID)
        GROUP BY m.is_from_me, m.handle_id
    """ % dict(sticker=schema.sticker, normal=schema.normal())
    return conn.execute(sql, (start_ns, end_ns)).fetchall()


def texts(conn, schema, start_ns, end_ns):
    """Text mode only: (rowid, is_from_me, text, attributedBody) for counted messages."""
    sql = """
        SELECT m.ROWID, m.is_from_me, m.text, %(body)s
        FROM message m
        WHERE m.date >= ? AND m.date < ? AND %(normal)s
          AND EXISTS (SELECT 1 FROM chat_message_join cmj WHERE cmj.message_id = m.ROWID)
    """ % dict(body=schema.body, normal=schema.normal())
    return conn.execute(sql, (start_ns, end_ns))
