"""Checks on the Mac app's security setup: who may read what, and who may reach the network.

These read the entitlement files and source, so they run without building anything.
"""
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "app" / "Resources"
SRC = ROOT / "app" / "Sources"


def ents(name):
    with open(RES / name, "rb") as f:
        return plistlib.load(f)


class Entitlements(unittest.TestCase):
    def test_reader_has_no_network(self):
        e = ents("reader.entitlements")
        self.assertTrue(e.get("com.apple.security.app-sandbox"))
        self.assertFalse([k for k in e if ".network." in k], "the reader must not be able to connect anywhere")

    def test_reader_reads_only_messages_and_contacts(self):
        e = ents("reader.entitlements")
        allowed = {"com.apple.security.app-sandbox",
                   "com.apple.security.temporary-exception.files.home-relative-path.read-only"}
        self.assertEqual(set(e), allowed)
        self.assertEqual(sorted(e["com.apple.security.temporary-exception.files.home-relative-path.read-only"]),
                         ["/Library/Application Support/AddressBook/", "/Library/Messages/"])

    def test_window_cannot_read_messages(self):
        e = ents("app.entitlements")
        self.assertTrue(e.get("com.apple.security.app-sandbox"))
        self.assertFalse([k for k in e if "temporary-exception" in k or "files.all" in k or "absolute-path" in k])
        self.assertEqual(set(e), {"com.apple.security.app-sandbox",
                                  "com.apple.security.network.client",
                                  "com.apple.security.files.user-selected.read-write"})

    def test_uninstaller_signed_without_entitlements(self):
        script = (ROOT / "app" / "build_app.sh").read_text()
        line = next(l for l in script.splitlines() if l.startswith("codesign") and '"$UNI"' in l)
        self.assertNotIn("--entitlements", line)


class Source(unittest.TestCase):
    def read(self, sub):
        return "\n".join(p.read_text() for p in sorted((SRC / sub).glob("*.swift")))

    def test_reader_and_extractor_use_no_network_apis(self):
        code = self.read("Reader") + self.read("Extractor")
        for bad in ("URLSession", "NWConnection", "Network", "CFSocket", "socket(", "NSURLConnection", "URLRequest"):
            self.assertNotIn(bad, code, bad)

    def test_dev_overrides_only_in_debug(self):
        code = self.read("Reader")
        blocks = re.findall(r"#if DEBUG.*?#endif", code, re.S)
        self.assertTrue(blocks)
        self.assertIn('req["db"]', "".join(blocks))
        self.assertNotIn('req["db"]', re.sub(r"#if DEBUG.*?#endif", "", code, flags=re.S))

    def test_web_view_locked_down(self):
        code = self.read("App")
        self.assertIn(".nonPersistent()", code)
        self.assertIn("loadHTMLString(html, baseURL: nil)", code)
        self.assertIn('url == "about:blank"', code)

    def test_uninstaller_takes_no_input(self):
        code = self.read("Uninstaller")
        for bad in ("CommandLine", "environment", "UserDefaults", "argv"):
            self.assertNotIn(bad, code, bad)


if __name__ == "__main__":
    unittest.main()
