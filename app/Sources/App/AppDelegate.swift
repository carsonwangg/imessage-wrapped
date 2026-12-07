import AppKit
import WebKit

/// Owns the one window. The story page (template.html, bundled in the app) talks to this
/// class through a single message handler named "wrapped"; this class answers by calling
/// window.wrappedStatus(...) / window.wrappedSaved(...) in the page.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private var window: NSWindow!
    private var web: WKWebView!
    private var template = ""
    private var working = false
    private var watchTimer: Timer?
    private var checking = false
    private var resumeChecked = false
    /// Set while we're waiting on Full Disk Access, so a "Quit & Reopen" from System Settings
    /// lands straight back where the user was instead of at the start.
    private let awaitingKey = "awaitingAccess"
    /// Set for a few minutes once access comes on. Turning the switch on makes System Settings
    /// offer "Quit & Reopen"; the app doesn't need it, but if the user picks it anyway, the
    /// relaunched app goes straight back to making their Wrapped.
    private let resumeKey = "resumeUntil"

    // MARK: launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let url = Bundle.main.url(forResource: "template", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else {
            fatal("The app is damaged: its page is missing. Download it again.")
            return
        }
        template = html
        ImageSharer.cleanUp()                                // images left from last time it was shared
        buildMenu()
        buildWindow()
        showWelcome()
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkAccess()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { ImageSharer.cleanUp() }

    private func buildWindow() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let h = min(866, screen.height - 60), w = (h * 3 / 4).rounded()   // 3:4, like the page's stage
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "iMessage Wrapped"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.contentAspectRatio = NSSize(width: 3, height: 4)
        window.contentMinSize = NSSize(width: 450, height: 600)
        window.isRestorable = false
        window.delegate = self
        window.center()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()          // no cookies, caches or storage written to disk
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(WeakHandler(self), name: "wrapped")
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.allowsMagnification = false
        web.underPageBackgroundColor = .black
        web.isHidden = true                                  // avoid a white flash before the page paints
        window.contentView = web
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: pages

    private func showWelcome() { load(template) }

    private func load(_ html: String) {
        web.loadHTMLString(html, baseURL: nil)               // about:blank origin; nothing to fetch
    }

    private func status(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.wrappedStatus && window.wrappedStatus(\(json))", completionHandler: nil)
    }

    // MARK: make the Wrapped

    private func start(withText: Bool) {
        guard !working else { return }
        working = true
        status(["state": "working"])
        ReaderClient.makeStats(request: readerRequest(withText: withText)) { json, code in
            self.working = false
            if json != nil { self.stopWatching(); UserDefaults.standard.removeObject(forKey: self.awaitingKey) }
            #if DEBUG
            if let json = json, let doc = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
               let photos = doc["photos"] as? [String: String] {
                debugLog("photos: " + photos.keys.sorted().map { "\($0)=\(photos[$0]!.count)" }.joined(separator: " "))
            }
            #endif
            if let json = json, let html = Inject.page(self.template, json: json) {
                self.load(html)
            } else if code == "access" {
                self.status(["state": "access"])
                UserDefaults.standard.set(true, forKey: self.awaitingKey)
                self.startWatching()
            } else {
                self.status(["state": "error", "message": "Something went wrong reading your messages."])
            }
        }
    }

    private func readerRequest(withText: Bool) -> [String: Any] {
        var req: [String: Any] = ["withText": withText]
        #if DEBUG
        // Development builds only: pass fixture paths through to the reader.
        let env = ProcessInfo.processInfo.environment
        for (k, e) in [("db", "WRAPPED_DB"), ("contacts", "WRAPPED_CONTACTS"), ("now", "WRAPPED_NOW"), ("tz", "WRAPPED_TZ")] {
            if let v = env[e] { req[k] = v }
        }
        #endif
        return req
    }

    // MARK: waiting for Full Disk Access
    // macOS has no way for an app to switch this on itself. So while the user does it, the app
    // checks every second and a half (and whenever it comes back to the front), and carries on
    // by itself the moment it can read Messages.

    private func startWatching() {
        guard watchTimer == nil else { return }
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkAccess() }
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        AccessHelper.shared.hide()
    }

    private func checkAccess() {
        guard watchTimer != nil, !checking, !working else { return }
        checking = true
        ReaderClient.canRead(request: readerRequest(withText: true)) { ok in
            self.checking = false
            guard ok, self.watchTimer != nil else { return }
            self.stopWatching()
            UserDefaults.standard.set(Date().timeIntervalSince1970 + 180, forKey: self.resumeKey)
            self.bringForward()
            debugLog("access granted")
            self.status(["state": "granted"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { self.start(withText: true) }
        }
    }

    /// Put the window back in front of System Settings. macOS 14 and later don't let an app
    /// in the background take focus by itself, so the window is ordered to the front directly
    /// (that's allowed), and it also asks to be activated, which works when macOS lets it.
    private func bringForward() {
        NSApp.unhide(nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    // MARK: messages from the page

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "wrapped", let body = message.body as? [String: Any],
              let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "start": start(withText: true)              // words and emoji are always included
        case "openSettings":
            Settings.openFullDiskAccess()
            AccessHelper.shared.show()
            startWatching()
        case "save": if let png = pngFrom(body["data"]) { savePNG(png, name: ImageSharer.fileName(body["name"])) }
        case "share":
            if let png = pngFrom(body["data"]) { share(png, name: ImageSharer.fileName(body["name"]), anchor: rect(body["anchor"])) }
        case "shareSlide": shareSlide(name: ImageSharer.fileName(body["name"]), area: rect(body["rect"]), anchor: rect(body["anchor"]))
        case "restart": showWelcome()
        case "uninstall": Uninstaller.run(from: window)
        default: break
        }
    }

    private func pngFrom(_ raw: Any?) -> Data? {
        let prefix = "data:image/png;base64,"
        guard let dataURL = raw as? String, dataURL.hasPrefix(prefix),
              let png = Data(base64Encoded: String(dataURL.dropFirst(prefix.count))),
              png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return png
    }

    /// A rectangle from the page ({x, y, w, h} in CSS pixels, top-left origin), in the web view's coordinates.
    private func rect(_ raw: Any?) -> NSRect? {
        guard let d = raw as? [String: Any], let x = (d["x"] as? NSNumber)?.doubleValue, let y = (d["y"] as? NSNumber)?.doubleValue,
              let w = (d["w"] as? NSNumber)?.doubleValue, let h = (d["h"] as? NSNumber)?.doubleValue,
              [x, y, w, h].allSatisfy({ $0.isFinite }), w > 0, h > 0 else { return nil }
        var r = NSRect(x: x, y: y, width: w, height: h).intersection(web.bounds)
        if r.isEmpty { return nil }
        if !web.isFlipped { r.origin.y = web.bounds.height - r.maxY }
        return r
    }

    /// Takes a picture of the slide as it is on screen (the page hides its buttons first), then shares it.
    private func shareSlide(name: String, area: NSRect?, anchor: NSRect?) {
        let config = WKSnapshotConfiguration()
        if let area = area { config.rect = area.insetBy(dx: 1, dy: 1) }   // no hairline from the window behind
        config.afterScreenUpdates = true
        let scale = window.backingScaleFactor
        let width = config.rect.isEmpty ? web.bounds.width : config.rect.width
        if width * scale < 1080 { config.snapshotWidth = NSNumber(value: Double(1080 / scale)) }  // at least 1080 px wide
        web.takeSnapshot(with: config) { image, _ in
            self.web.evaluateJavaScript("window.wrappedSnapDone && window.wrappedSnapDone()", completionHandler: nil)
            guard let image = image, let png = ImageSharer.pngData(image) else { NSSound.beep(); return }
            self.share(png, name: name, anchor: anchor)
        }
    }

    private func share(_ png: Data, name: String, anchor: NSRect?) {
        let at = anchor ?? NSRect(x: web.bounds.midX - 1, y: web.bounds.midY - 1, width: 2, height: 2)
        ImageSharer.shared.share(png, name: name, from: web, at: at) { [weak self] png, name in self?.savePNG(png, name: name) }
    }

    private func savePNG(_ png: Data, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                let json = (try? JSONSerialization.data(withJSONObject: [url.lastPathComponent], options: []))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                self.web.evaluateJavaScript("window.wrappedSaved && window.wrappedSaved(\(json)[0])", completionHandler: nil)
            } catch {
                NSSound.beep()
            }
        }
    }

    // MARK: navigation lock-down: the only page this view ever shows is the one we hand it

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url?.absoluteString ?? ""
        let ok = action.navigationType == .other && (url == "about:blank" || url.isEmpty) && action.targetFrame?.isMainFrame == true
        debugLog("navigation \(url) type=\(action.navigationType.rawValue) allowed=\(ok)")
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        debugLog("didFinish")
        webView.isHidden = false
        window.makeFirstResponder(webView)
        // Reopened while waiting for Full Disk Access (e.g. "Quit & Reopen" in System Settings):
        // skip the hello and try again straight away.
        if !resumeChecked {
            resumeChecked = true
            let d = UserDefaults.standard
            let resume = d.double(forKey: resumeKey) > Date().timeIntervalSince1970
            d.removeObject(forKey: resumeKey)
            if resume || d.bool(forKey: awaitingKey) { start(withText: true) }
        }
        #if DEBUG
        // Development builds only: log what the page shows, and with WRAPPED_AUTOSTART=1 make
        // the Wrapped straight away, so a test can run without clicking.
        webView.evaluateJavaScript("document.body.innerText.replace(/\\s+/g,' ').slice(0,160)") { r, _ in
            debugLog("page: \(r ?? "nil")")
        }
        if ProcessInfo.processInfo.environment["WRAPPED_SHOW_HELPER"] == "1" { AccessHelper.shared.show() }
        if ProcessInfo.processInfo.environment["WRAPPED_AUTOSTART"] == "1", !autostarted {
            autostarted = true
            start(withText: true)
        } else if autostarted, let n = Int(ProcessInfo.processInfo.environment["WRAPPED_SNAPTEST_SLIDE"] ?? "") {
            // With WRAPPED_SNAPTEST=1 too, the share menu isn't shown; the image's path is logged.
            let js = "for (var i = 0; i < \(n); i++) document.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowRight'}));"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                webView.evaluateJavaScript(js, completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    webView.evaluateJavaScript("var b = document.getElementById('arw-share'); b && !b.classList.contains('off') ? (b.click(), 'slide') : (document.getElementById('save-png').click(), 'card')") { r, _ in
                        debugLog("snaptest clicked: \(r ?? "nil")")
                    }
                }
            }
        }
        #endif
    }
    #if DEBUG
    private var autostarted = false
    #endif

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { debugLog("didFail \(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { debugLog("didFailProvisional \(error)") }

    private var lastCrash = Date.distantPast
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        debugLog("web content process ended")
        // Reload once; if it keeps failing, stop instead of looping.
        if Date().timeIntervalSince(lastCrash) > 10 { lastCrash = Date(); showWelcome() }
        else { fatal("The page stopped working. Quit and open the app again.") }
    }

    // MARK: menu

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About iMessage Wrapped", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Uninstall iMessage Wrapped…", action: #selector(uninstallMenu), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide iMessage Wrapped", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit iMessage Wrapped", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Start Over", action: #selector(startOverMenu), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Save Image…", action: #selector(saveMenu), keyEquivalent: "s").target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = file

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = win
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }

    @objc private func uninstallMenu() { Uninstaller.run(from: window) }
    @objc private func startOverMenu() { if !working { stopWatching(); showWelcome() } }
    @objc private func saveMenu() { web.evaluateJavaScript("window.wrappedSave && window.wrappedSave()", completionHandler: nil) }

    private func fatal(_ text: String) {
        let a = NSAlert(); a.messageText = "iMessage Wrapped can't start"; a.informativeText = text
        a.runModal(); NSApp.terminate(nil)
    }
}

/// WKUserContentController holds its handlers strongly; this breaks the cycle.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

func debugLog(_ s: @autoclosure () -> String) {
    #if DEBUG
    FileHandle.standardError.write((s() + "\n").data(using: .utf8)!)
    #endif
}
