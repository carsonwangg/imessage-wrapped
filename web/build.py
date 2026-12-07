"""Bundle web/src into one self-contained template.html with a strict Content-Security-Policy.

Stdlib only. Usage:
  python3 -I web/build.py                        # writes template.html (no data)
  python3 -I web/build.py --data stats.sample.json --out preview.html
"""
import argparse
import base64
import hashlib
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "web" / "src"
PLACEHOLDER = '<script id="wrapped-data" type="application/json"></script>'

FORBIDDEN = [r"\bfetch\s*\(", r"XMLHttpRequest", r"WebSocket", r"sendBeacon", r"EventSource",
             r"https?://", r"\bimport\s*\(", r"\beval\s*\(", r"new Function"]


def build() -> str:
    css = (SRC / "app.css").read_text()
    js = (SRC / "app.js").read_text()
    for pat in FORBIDDEN:
        for name, text in (("app.js", js), ("app.css", css)):
            if re.search(pat, text):
                raise SystemExit(f"refusing to build: {name} matches forbidden pattern {pat!r}")
    if "</script" in js.lower() or "</style" in css.lower():
        raise SystemExit("refusing to build: a closing tag appears inside the inline code")
    digest = base64.b64encode(hashlib.sha256(js.encode()).digest()).decode()
    csp = ("default-src 'none'; "
           f"script-src 'sha256-{digest}'; "
           "style-src 'unsafe-inline'; "
           "img-src data: blob:; "
           "font-src 'none'; connect-src 'none'; media-src 'none'; object-src 'none'; "
           "frame-src 'none'; worker-src 'none'; manifest-src 'none'; "
           "base-uri 'none'; form-action 'none'")
    html = (SRC / "index.html").read_text()
    html = html.replace("__CSP__", csp).replace("__CSS__", css).replace("__JS__", js)
    assert html.count(PLACEHOLDER) == 1
    return html


def inject(html: str, data: dict) -> str:
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    payload = payload.replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")
    return html.replace(PLACEHOLDER, f'<script id="wrapped-data" type="application/json">{payload}</script>', 1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", help="stats JSON to embed (for previews)")
    ap.add_argument("--out", default=str(ROOT / "template.html"))
    a = ap.parse_args()
    html = build()
    if a.data:
        html = inject(html, json.loads(Path(a.data).read_text()))
    Path(a.out).write_text(html)
    print(f"wrote {a.out} ({len(html):,} bytes)")


if __name__ == "__main__":
    main()
