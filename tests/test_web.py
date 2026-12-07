"""Checks on the bundled page: strict CSP, no network code, safe data injection."""
import base64
import hashlib
import importlib.util
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("webbuild", ROOT / "web" / "build.py")
webbuild = importlib.util.module_from_spec(spec)
spec.loader.exec_module(webbuild)


class WebBundleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.html = webbuild.build()

    def csp(self):
        m = re.search(r'http-equiv="Content-Security-Policy" content="([^"]+)"', self.html)
        self.assertIsNotNone(m)
        return m.group(1)

    def test_csp_blocks_network(self):
        csp = self.csp()
        for d in ["default-src 'none'", "connect-src 'none'", "font-src 'none'", "form-action 'none'", "base-uri 'none'"]:
            self.assertIn(d, csp)
        self.assertNotIn("unsafe-eval", csp)
        self.assertNotRegex(csp, r"https?:")

    def test_script_hash_matches_inline_script(self):
        scripts = re.findall(r"<script>(.*?)</script>", self.html, re.S)
        self.assertEqual(len(scripts), 1)
        digest = base64.b64encode(hashlib.sha256(scripts[0].encode()).digest()).decode()
        self.assertIn(f"'sha256-{digest}'", self.csp())

    def test_no_remote_references(self):
        self.assertNotRegex(self.html, r"https?://")
        for pat in ["fetch(", "XMLHttpRequest", "WebSocket", "sendBeacon", "EventSource", "<link", "@import", "src=\"http"]:
            self.assertNotIn(pat, self.html)

    def test_single_data_placeholder(self):
        self.assertEqual(self.html.count(webbuild.PLACEHOLDER), 1)

    def test_injection_cannot_break_out(self):
        evil = {"meta": {"owner_name": "</script><script>alert(1)</script><!--"}}
        out = webbuild.inject(self.html, evil)
        body = out.split('<script id="wrapped-data" type="application/json">', 1)[1].split("</script>", 1)[0]
        self.assertEqual(json.loads(body)["meta"]["owner_name"], evil["meta"]["owner_name"])
        self.assertNotIn("</script", body.lower())
        self.assertNotIn("<!--", body)

    def test_names_are_escaped_before_rendering(self):
        js = (ROOT / "web" / "src" / "app.js").read_text()
        # every person name goes through esc(); no raw innerHTML of data fields
        self.assertIn("function esc(", js)
        self.assertNotRegex(js, r"innerHTML\s*=\s*[^;]*\.name\b(?![^;]*esc\()")


if __name__ == "__main__":
    unittest.main()
