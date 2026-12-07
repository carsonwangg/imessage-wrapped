import AppKit

/// The small floating card shown beside System Settings while the user turns on Full Disk
/// Access. macOS doesn't let an app grant itself that switch, so this makes the manual step as
/// short as it can be: the app's icon is right there to drag into the list if it isn't
/// listed yet, and the card goes away by itself once access is on.
final class AccessHelper: NSObject {
    static let shared = AccessHelper()
    private var panel: NSPanel?
    private var placeTries = 0

    func show() {
        if panel == nil { panel = makePanel() }
        guard let panel = panel else { return }
        placeTries = 0
        place(panel)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 128),
                        styleMask: [.titled, .closable, .nonactivatingPanel, .hudWindow, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "iMessage Wrapped"
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let icon = DragIcon(url: Bundle.main.bundleURL)
        icon.image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.toolTip = "Drag into the Full Disk Access list"

        let title = NSTextField(labelWithString: "Switch on iMessage Wrapped")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let body = NSTextField(wrappingLabelWithString: "Not in the list? Drag this icon into it. If macOS asks you to quit, click Later. There’s no need.")
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 190

        let text = NSStackView(views: [title, body])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        let row = NSStackView(views: [icon, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64)])
        p.contentView = row
        p.setContentSize(row.fittingSize)
        return p
    }

    /// Put the card just right of the System Settings window (or left, if there's no room).
    /// Window positions are public; window titles and contents are not read.
    private func place(_ panel: NSPanel) {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").map { $0.processIdentifier })
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let frames: [CGRect] = list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 300 else { return nil }
            return r
        }
        guard let screen = NSScreen.screens.first, let settings = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            // Settings isn't on screen yet: try again shortly, meanwhile sit bottom-right.
            if let vf = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: vf.maxX - panel.frame.width - 24, y: vf.minY + 24))
            }
            placeTries += 1
            if placeTries < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak panel] in
                    if let self = self, let panel = panel, panel.isVisible { self.place(panel) }
                }
            }
            return
        }
        // CG window bounds use a top-left origin on the primary screen; AppKit uses bottom-left.
        let top = screen.frame.maxY - settings.minY
        let size = panel.frame.size
        var x = settings.maxX + 12
        let vf = (NSScreen.screens.first { $0.frame.contains(NSPoint(x: settings.midX, y: screen.frame.maxY - settings.midY)) } ?? screen).visibleFrame
        if x + size.width > vf.maxX { x = settings.minX - size.width - 12 }
        if x < vf.minX { x = settings.maxX - size.width - 16 }
        let y = max(vf.minY + 12, min(top - size.height - 60, vf.maxY - size.height))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

/// The app's icon, draggable: dropping it on the Full Disk Access list adds the app.
final class DragIcon: NSImageView, NSDraggingSource {
    private let url: URL
    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
        isEditable = false
        imageScaling = .scaleProportionallyUpOrDown
    }
    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
