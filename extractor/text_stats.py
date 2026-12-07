"""Opt-in word stats (--with-text). Text is read in memory and reduced to totals;
no message text is kept, and no token is reported unless you sent it 15+ times."""
import re
from collections import Counter

MIN_COUNT = 15   # privacy guard: a token must be sent at least this many times

STOPWORDS = set("""
a about above after again all also am an and any are aren't as at be because been before
being below between both but by can can't cannot could couldn't did didn't do does doesn't
doing don't down during each even ever every few for from further get gets getting got had
hadn't has hasn't have haven't having he he'd he'll he's her here here's hers herself him
himself his how how's i i'd i'll i'm i've if in into is isn't it it's its itself just let's
like make me more most much must mustn't my myself need no nor not now of off ok okay on once
one only or other ought our ours ourselves out over own really said same say see she she'd
she'll she's should shouldn't so some still such than that that's the their theirs them
themselves then there there's these they they'd they'll they're they've thing things think
this those though through time to today tomorrow tonight too under until up us very want
was wasn't way we we'd we'll we're we've well were weren't what what's when when's where
where's which while who who's whom why why's will with won't would wouldn't yeah yes yet you
you'd you'll you're you've your yours yourself yourselves im dont cant wont didnt isnt thats
youre ive ill id gonna wanna gotta going know good back day go come came lot right sure
""".split())

URL_RE = re.compile(r"(https?://\S+|www\.\S+|\S+@\S+\.\S+)", re.I)
WORD_RE = re.compile(r"[a-z][a-z']*[a-z]|[a-z]")
EMOJI_RE = re.compile(
    "(?:[\U0001F1E6-\U0001F1FF]{2})"                       # flags
    "|(?:[\U0001F300-\U0001FAFF☀-➿‼⁉⭐⭕⌚-⏿]"
    "[️\U0001F3FB-\U0001F3FF]*"
    "(?:‍[\U0001F300-\U0001FAFF☀-➿][️\U0001F3FB-\U0001F3FF]*)*)")
# Slang and texting abbreviations, keyed by their spelling with repeated letters squeezed
# out (so "brooo" counts as "bro" and "sheeesh" as "sheesh"). Laughs are counted separately.
def squeeze(word):
    """Remove apostrophes and squeeze runs of one letter to one: "brooo" -> "bro"."""
    out = []
    for c in word.replace("'", ""):
        if not out or out[-1] != c:
            out.append(c)
    return "".join(out)


SLANG = {squeeze(w): w for w in """
fr frfr ngl tbh tbf idk idc imo imho lowkey highkey istg smh ong deadass bruh bro omg rn wyd
hbu wbu ily ilysm jk nvm btw ikr tysm ofc sus bet slay vibes sheesh ayo yuh dawg fam bussin
periodt yessir nah aight ight yk lmk hmu tmrw tmr brb ttyl fyi irl smth fs icl iykyk bffr
goated wtf wya
""".split()}
LAUGH_NAMES = ("lol", "lmao", "haha", "skull", "sob")

LAUGHS = {
    "lol": re.compile(r"\blo+l(?:o+l)*\b"),
    "lmao": re.compile(r"\blma+o+\b"),
    "haha": re.compile(r"\bha(?:ha)+h?\b"),
}


def decode_attributed_body(blob):
    """Pull the plain string out of message.attributedBody (an NSAttributedString in
    NSArchiver typedstream format). Returns None if it can't be found."""
    if not blob:
        return None
    b = bytes(blob)
    i = b.find(b"NSString")
    if i < 0:
        i = b.find(b"NSMutableString")
        if i < 0:
            return None
    j = b.find(b"+", i, i + 32)            # the '+' type tag precedes the length
    if j < 0:
        return None
    k = j + 1
    if k >= len(b):
        return None
    n = b[k]
    k += 1
    if n == 0x81:
        n = int.from_bytes(b[k:k + 2], "little")
        k += 2
    elif n == 0x82:
        n = int.from_bytes(b[k:k + 4], "little")
        k += 4
    elif n >= 0x80:
        return None
    return b[k:k + n].decode("utf-8", errors="replace")


def message_text(text, body):
    if text:
        return text
    return decode_attributed_body(body)


def clean(text):
    return (text or "").replace("￼", "").strip()


def tokens(text):
    t = URL_RE.sub(" ", text.lower().replace("’", "'"))
    return [w.strip("'") for w in WORD_RE.findall(t)]


class WordStats:
    def __init__(self, exclude_names):
        self.mine = Counter()
        self.theirs = Counter()
        self.my_total = 0
        self.their_total = 0
        self.emoji = Counter()
        self.laughs = Counter()
        self.slang = Counter()
        self.exclude = set(exclude_names)

    def add(self, text, from_me):
        text = clean(text)
        if not text:
            return
        words = tokens(text)
        if from_me:
            self.mine.update(words)
            self.my_total += len(words)
            for w in words:
                sl = SLANG.get(squeeze(w))
                if sl:
                    self.slang[sl] += 1
            self.emoji.update(EMOJI_RE.findall(text))
            low = text.lower()
            for name, rx in LAUGHS.items():
                self.laughs[name] += len(rx.findall(low))
            self.laughs["skull"] += text.count("\U0001F480")
            self.laughs["sob"] += text.count("\U0001F62D")
        else:
            self.theirs.update(words)
            self.their_total += len(words)

    def top_slang(self, n=5):
        return [{"word": w, "count": c}
                for w, c in sorted(self.slang.items(), key=lambda kv: (-kv[1], kv[0]))
                if c >= MIN_COUNT][:n]

    def top_emoji(self, n=5):
        return [{"emoji": e, "count": c}
                for e, c in sorted(self.emoji.items(), key=lambda kv: (-kv[1], kv[0]))
                if c >= MIN_COUNT][:n]

    def laugh_counts(self):
        return {k: self.laughs[k] for k in LAUGH_NAMES}


def laugh_vector(text):
    """[lol, lmao, haha, 💀, 😭] counts in one text."""
    low = text.lower()
    return [len(LAUGHS["lol"].findall(low)), len(LAUGHS["lmao"].findall(low)),
            len(LAUGHS["haha"].findall(low)), text.count("\U0001F480"), text.count("\U0001F62D")]


class Style:
    """How someone writes, as totals over the texts they sent (for the Texting Twin)."""

    def __init__(self):
        self.n = self.chars = self.emoji = self.lower = self.letter = self.period = 0
        self.laughs = [0] * 5
        self.emojis = Counter()

    def add(self, text):
        self.n += 1
        self.chars += len(text)
        es = EMOJI_RE.findall(text)
        self.emoji += len(es)
        self.emojis.update(es)
        for i, v in enumerate(laugh_vector(text)):
            self.laughs[i] += v
        c = text[0]
        if "a" <= c <= "z":
            self.lower += 1
            self.letter += 1
        elif "A" <= c <= "Z":
            self.letter += 1
        if text.endswith(".") and not text.endswith(".."):
            self.period += 1

    def top_laugh(self):
        """Index into LAUGH_NAMES of the most-used laugh, or None under 10 laughs."""
        if sum(self.laughs) < 10:
            return None
        return max(range(5), key=lambda i: (self.laughs[i], -i))

    def top_emoji(self, minimum=5):
        if not self.emojis:
            return None
        e = min(self.emojis, key=lambda k: (-self.emojis[k], k))
        return e if self.emojis[e] >= minimum else None
