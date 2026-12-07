import AppKit

/// Talks to Wrapped Reader, the XPC service that does the reading in its own sandbox.
enum ReaderClient {
    static func makeStats(request: [String: Any], done: @escaping (Data?, String?) -> Void) {
        let conn = NSXPCConnection(serviceName: readerServiceName)
        conn.remoteObjectInterface = NSXPCInterface(with: ReaderProtocol.self)
        var finished = false
        func finish(_ d: Data?, _ c: String?) {
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                conn.invalidate()
                done(d, c)
            }
        }
        conn.interruptionHandler = { finish(nil, "failed") }
        conn.resume()
        let proxy = conn.remoteObjectProxyWithErrorHandler { _ in finish(nil, "failed") } as? ReaderProtocol
        let body = (try? JSONSerialization.data(withJSONObject: request)) ?? Data("{}".utf8)
        proxy?.makeStats(body) { d, c in finish(d, c) }
        if proxy == nil { finish(nil, "failed") }
    }
}

extension ReaderClient {
    static func canRead(request: [String: Any], done: @escaping (Bool) -> Void) {
        let conn = NSXPCConnection(serviceName: readerServiceName)
        conn.remoteObjectInterface = NSXPCInterface(with: ReaderProtocol.self)
        var finished = false
        func finish(_ ok: Bool) {
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                conn.invalidate()
                done(ok)
            }
        }
        conn.interruptionHandler = { finish(false) }
        conn.resume()
        let proxy = conn.remoteObjectProxyWithErrorHandler { _ in finish(false) } as? ReaderProtocol
        let body = (try? JSONSerialization.data(withJSONObject: request)) ?? Data("{}".utf8)
        proxy?.canRead(body) { ok in finish(ok) }
        if proxy == nil { finish(false) }
    }
}

enum Inject {
    static let placeholder = "<script id=\"wrapped-data\" type=\"application/json\"></script>"

    /// Put the stats JSON into the page's data tag, escaped so nothing in it can close the
    /// tag or be read as HTML.
    static func page(_ template: String, json: Data) -> String? {
        guard var data = String(data: json, encoding: .utf8),
              template.components(separatedBy: placeholder).count == 2 else { return nil }
        data = data.replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let filled = placeholder.replacingOccurrences(of: "></script>", with: ">" + data + "</script>")
        return template.replacingOccurrences(of: placeholder, with: filled)
    }
}

enum Settings {
    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// "Uninstall iMessage Wrapped…": after the user confirms, hands off to the small uninstaller
/// inside the app (Contents/Helpers), which removes the app, its folders and its permission.
/// A sandboxed app can't do those last steps itself.
enum Uninstaller {
    static func run(from window: NSWindow) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Uninstall iMessage Wrapped?"
        a.informativeText = "This moves the app to the Trash, clears what it kept on this Mac, and removes its Full Disk Access permission. Your messages and contacts aren’t touched, and images you saved stay where you put them."
        a.addButton(withTitle: "Uninstall").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn { perform(window) }
        }
    }

    private static func perform(_ window: NSWindow) {
        wipeOwnContainer()
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Uninstall iMessage Wrapped.app")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: helper, configuration: cfg) { _, error in
            DispatchQueue.main.async {
                if error == nil { NSApp.terminate(nil); return }
                // Fallback: show the app in Finder so it can be dragged to the Trash.
                let a = NSAlert()
                a.messageText = "Drag iMessage Wrapped to the Trash"
                a.informativeText = "Then remove it from Full Disk Access in System Settings › Privacy & Security."
                a.addButton(withTitle: "Show in Finder")
                a.runModal()
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                NSApp.terminate(nil)
            }
        }
    }

    /// Empties this app's own sandbox container (the only place it can write). Refuses to
    /// run unless it really is inside its sandbox container.
    static func wipeOwnContainer() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: id)
        let home = NSHomeDirectory()
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
              home.hasSuffix("/Library/Containers/\(id)/Data") else { return }
        let lib = URL(fileURLWithPath: home).appendingPathComponent("Library")
        for rel in ["Caches/\(id)", "WebKit", "HTTPStorages/\(id)", "Saved Application State/\(id).savedState",
                    "Preferences/\(id).plist", "Application Support/\(id)"] {
            let u = lib.appendingPathComponent(rel)
            if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            try? FileManager.default.removeItem(at: u)
        }
    }
}
