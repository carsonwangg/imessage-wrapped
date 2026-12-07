"""Match Messages handles (phone numbers, emails) to AddressBook contacts, read-only."""
import re
import sqlite3
from pathlib import Path

import queries


def normalize_phone(s):
    """E.164, assuming +1 when the country code is missing. None if no digits."""
    s = (s or "").strip()
    digits = re.sub(r"\D", "", s)
    if not digits:
        return None
    if s.startswith("+"):
        return "+" + digits
    if s.startswith("00") and len(digits) > 4:
        return "+" + digits[2:]
    if len(digits) == 10:
        return "+1" + digits
    if len(digits) == 11 and digits[0] == "1":
        return "+" + digits
    return digits if len(digits) <= 6 else "+" + digits


def normalize_handle(h):
    h = (h or "").strip()
    if "@" in h:
        return h.lower()
    n = normalize_phone(h)
    return n if n else h.lower()


def is_short_code(handle_id):
    """2FA / shipping senders: all digits, 6 or fewer of them. Alphanumeric sender
    names (no @, contains letters, e.g. 'USPS') are treated the same way."""
    h = (handle_id or "").strip()
    bare = h.lstrip("+")
    if bare.isdigit():
        return len(bare) <= 6
    return "@" not in h and bool(re.search(r"[A-Za-z]", h))


def find_dbs(contacts_dir):
    root = Path(contacts_dir).expanduser()
    found = sorted(root.glob("AddressBook-v22.abcddb")) + sorted(root.glob("Sources/*/AddressBook-v22.abcddb"))
    return found


class Contacts:
    def __init__(self):
        self.records = {}      # key -> dict(first, last, nick, org)
        self.by_handle = {}    # normalized handle -> key
        self.by_last10 = {}    # last 10 digits -> key (fallback for odd formats)
        self.me_key = None
        self.me_handles = set()

    @classmethod
    def load(cls, contacts_dir):
        c = cls()
        for i, path in enumerate(find_dbs(contacts_dir)):
            try:
                conn = queries.open_ro(path)
            except sqlite3.OperationalError:
                continue
            try:
                c._load_one(conn, i)
            finally:
                conn.close()
        return c

    def _load_one(self, conn, i):
        cols = queries.columns(conn, "ZABCDRECORD")
        me_col = "ZCONTAINERWHERECONTACTISME" if "ZCONTAINERWHERECONTACTISME" in cols else "NULL"
        nick = "ZNICKNAME" if "ZNICKNAME" in cols else "NULL"
        org = "ZORGANIZATION" if "ZORGANIZATION" in cols else "NULL"
        for pk, first, last, nk, og, is_me in conn.execute(
                "SELECT Z_PK, ZFIRSTNAME, ZLASTNAME, %s, %s, %s FROM ZABCDRECORD" % (nick, org, me_col)):
            key = "%d:%d" % (i, pk)
            self.records[key] = dict(first=(first or "").strip(), last=(last or "").strip(),
                                     nick=(nk or "").strip(), org=(og or "").strip())
            if is_me and self.me_key is None:
                self.me_key = key
        for owner, number in conn.execute("SELECT ZOWNER, ZFULLNUMBER FROM ZABCDPHONENUMBER"):
            self._add_handle("%d:%d" % (i, owner), normalize_phone(number))
        email_cols = queries.columns(conn, "ZABCDEMAILADDRESS")
        addr = "COALESCE(ZADDRESSNORMALIZED, ZADDRESS)" if "ZADDRESSNORMALIZED" in email_cols else "ZADDRESS"
        for owner, email in conn.execute("SELECT ZOWNER, %s FROM ZABCDEMAILADDRESS" % addr):
            if email:
                self._add_handle("%d:%d" % (i, owner), email.strip().lower())

    def _add_handle(self, key, norm):
        if not norm or key not in self.records:
            return
        if key == self.me_key:
            self.me_handles.add(norm)
        self.by_handle.setdefault(norm, key)
        digits = re.sub(r"\D", "", norm)
        if "@" not in norm and len(digits) >= 10:
            self.by_last10.setdefault(digits[-10:], key)

    def lookup(self, handle_id):
        norm = normalize_handle(handle_id)
        if norm in self.by_handle:
            return self.by_handle[norm]
        digits = re.sub(r"\D", "", norm)
        if "@" not in norm and len(digits) >= 10:
            return self.by_last10.get(digits[-10:])
        return None

    def is_me(self, handle_id):
        norm = normalize_handle(handle_id)
        if norm in self.me_handles:
            return True
        return self.me_key is not None and self.lookup(handle_id) == self.me_key

    def owner_first_name(self):
        if self.me_key is None:
            return None
        return self.records[self.me_key]["first"] or None

    def all_name_tokens(self):
        """Lower-case first/last/nick names of every contact, used to keep names out of
        the word stats."""
        out = set()
        for rec in self.records.values():
            for part in (rec["first"], rec["last"], rec["nick"]):
                for w in re.findall(r"[a-z]+", part.lower()):
                    out.add(w)
        return out
