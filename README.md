# iMessage Wrapped 2026

Your year in texts, as a story you tap through: your top 5, your #1, group chat leaderboards, who leaves you on read, your texting type, your Texting Twin, and a card to share at the end.

It's a small Mac app (about 1.4 MB). Everything is worked out on your Mac, and nothing is uploaded anywhere.

**[Download for Mac](https://github.com/carsonwangg/imessage-wrapped/releases/latest/download/iMessage-Wrapped.dmg)**

[Try the demo with sample data](https://texts26.xyz/demo.html) or visit the [website](https://texts26.xyz/).

Needs macOS 13 or later. Works on Apple Silicon and Intel Macs.

## Opening it the first time

The app isn't signed with a paid Apple developer account yet, so macOS stops it the first time you open it:

1. Open **iMessage-Wrapped.dmg** and drag **iMessage Wrapped** into Applications. Open it from Applications. macOS says Apple could not verify it. Click **Done**.
2. Open **System Settings > Privacy & Security**, scroll down to Security, and click **Open Anyway** next to "iMessage Wrapped was blocked". Enter your password, then click **Open**.
3. The app asks for **Full Disk Access** so it can read your Messages history. It opens the right Settings page and shows you what to switch on.

Comfortable with Terminal? This one line does steps 1 and 2 for you (it downloads the app, copies it into Applications and opens it). You can [read the script](docs/install.sh) first:

```bash
curl -fsSL https://texts26.xyz/install | bash
```

You only do this once. When you're done, choose **Uninstall** on the last slide (or from the app menu). It moves the app to the Trash and switches its Full Disk Access back off.

## Privacy

- **Nothing leaves your Mac.** The part that reads your messages runs in Apple's App Sandbox with no network access at all, and it can only read the Messages and Contacts folders. The window that shows your story blocks every connection to the internet.
- **Only counts are kept.** To find your top slang and emoji, the app reads message text in memory and keeps just the counts. Apart from your first text of the year on the opening slide, it never shows the messages themselves.
- **Nothing is saved.** No copy of your messages or results is written to disk. Share images go in a temporary folder that's cleared when the app quits.
- **People who aren't in your contacts are never named or ranked.**

The code is all here, so you can check any of this yourself. [METRICS.md](METRICS.md) explains how every stat is calculated.

## Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`), not Xcode.

```bash
./run.sh            # build and open the app
./run.sh --install  # also copy it to Applications
```

Run the tests with `/usr/bin/python3 -B -m unittest discover -s tests`. They use a fake Messages database made by `fixtures/make_fake_chatdb.py`, never real data.

## How it's put together

- `app/`: the Mac app in Swift. A sandboxed Reader reads `chat.db` and Contacts and works out the totals, and the window shows them in a web view.
- `extractor/`: the same calculations in Python, used as the reference. The tests check that both give identical results.
- `web/`: the story's HTML, CSS and JavaScript, bundled into one file by `web/build.py`.

Not affiliated with or endorsed by Apple. iMessage is a trademark of Apple Inc.

MIT License.
