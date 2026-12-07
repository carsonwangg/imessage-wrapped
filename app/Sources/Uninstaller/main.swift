// "Uninstall iMessage Wrapped": a tiny helper inside the app bundle, started by the app's
// Uninstall command after the user confirms. It is not sandboxed (a sandboxed app can't move
// itself to the Trash or reset its own privacy permissions), so it takes NO input at all:
// everything it touches is worked out from its own location plus fixed names below.
import AppKit

let appID = "app.wrapped.imessage"
let ids = [appID, "app.wrapped.imessage.reader"]

final class Uninstall: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // This helper lives at <app>/Contents/Helpers/Uninstall iMessage Wrapped.app
        let main = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard main.pathExtension == "app", Bundle(url: main)?.bundleIdentifier == appID else {
            finish("Couldn’t find iMessage Wrapped", "Drag it to the Trash yourself."); return
        }
        // Wait (up to 10 s) for the app to quit.
        for _ in 0..<50 where !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty {
            Thread.sleep(forTimeInterval: 0.2)
        }

        // 1. Forget its privacy permissions (Full Disk Access). They belong to the app's
        //    bundle id; the reader service has none of its own.
        let permsOK = run("/usr/bin/tccutil", ["reset", "All", appID])
        dlog("tccutil ok=\(permsOK)")

        // 2. Collect the folders macOS made for it. Fixed names only.
        let lib = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        var folders: [URL] = []
        for id in ids {
            for rel in ["Containers/\(id)", "Application Scripts/\(id)", "Saved Application State/\(id).savedState",
                        "Caches/\(id)", "HTTPStorages/\(id)", "WebKit/\(id)", "Preferences/\(id).plist"] {
                let u = lib.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: u.path) { folders.append(u) }
            }
        }

        // 3. Move those folders and the app (with this helper inside it) to the Trash.
        //    macOS protects sandbox folders from plain deletes, but lets them go to the Trash.
        //    macOS protects each app's sandbox folder (~/Library/Containers/<id>) so only the
        //    app itself or the person in Finder can remove it; the app already emptied its own
        //    before quitting, so what's left is macOS's bookkeeping, no data.
        NSWorkspace.shared.recycle(folders + [main]) { moved, error in
            dlog("recycle moved=\(moved.count) error=\(String(describing: error))")
            let left = folders.filter { moved[$0] == nil }
            let appGone = moved[main] != nil
            DispatchQueue.main.async {
                var notes: [String] = []
                if !appGone { notes.append("Drag iMessage Wrapped from Applications to the Trash.") }
                if !permsOK { notes.append("Remove it from Full Disk Access in System Settings › Privacy & Security.") }
                let done = notes.isEmpty
                if !left.isEmpty {
                    notes.append("macOS keeps \(left.count == 1 ? "one empty folder" : "\(left.count) empty folders") it made for the app. They hold none of your data. To remove them too, click Show Folders and drag them to the Trash.")
                }
                let title = done ? "iMessage Wrapped is uninstalled" : "Almost done"
                let text = (done ? ["The app and its Full Disk Access permission are gone. Your messages weren’t touched."] : []) + notes
                self.finish(title, text.joined(separator: "\n\n"), reveal: left)
            }
        }
    }

    private func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return false }
        return p.terminationStatus == 0
    }

    private func finish(_ title: String, _ text: String, reveal: [URL] = []) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        if !reveal.isEmpty { a.addButton(withTitle: "Show Folders") }
        if a.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting(reveal)
        }
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = Uninstall()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

func dlog(_ s: String) {
    #if DEBUG
    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wrapped-uninstall.log")
    if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write((s + "\n").data(using: .utf8)!); try? h.close() }
    else { try? (s + "\n").write(to: u, atomically: true, encoding: .utf8) }
    #endif
}
