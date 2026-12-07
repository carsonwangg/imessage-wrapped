import AppKit

/// Shares a slide image through the standard macOS share menu (Messages, AirDrop, Notes,
/// Photos…), with "Save Image…" added at the top. Nothing is sent anywhere unless the user
/// picks a destination in that menu.
///
/// The share menu needs a file, so each image is written to its own folder in this app's
/// temporary folder (inside its sandbox). Those are removed when the app quits or starts.
final class ImageSharer: NSObject, NSSharingServicePickerDelegate {
    static let shared = ImageSharer()
    private var png = Data()
    private var name = ""
    private var onSave: ((Data, String) -> Void)?

    private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true) }

    func share(_ png: Data, name: String, from view: NSView, at rect: NSRect, save: @escaping (Data, String) -> Void) {
        self.png = png
        self.name = name
        onSave = save
        let dir = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
        } catch {
            NSSound.beep()
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["WRAPPED_SNAPTEST"] == "1" { debugLog("share file: \(url.path)"); return }
        #endif
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    static func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        let icon = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage()
        let save = NSSharingService(title: "Save Image…", image: icon, alternateImage: nil) { [weak self] in
            guard let self = self else { return }
            self.onSave?(self.png, self.name)
        }
        return [save] + proposed
    }

    /// A safe file name from the page: letters, digits, spaces and a little punctuation, ending in .png.
    static func fileName(_ raw: Any?) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        var s = String(String.UnicodeScalarView(((raw as? String) ?? "").unicodeScalars.filter { allowed.contains($0) }))
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix(".") { s = "" }
        if !s.lowercased().hasSuffix(".png") { s += ".png" }
        if s.count > 90 || s == ".png" { s = "iMessage Wrapped.png" }
        return s
    }

    /// PNG bytes for an image, at its full pixel size.
    static func pngData(_ image: NSImage) -> Data? {
        var r = NSRect(origin: .zero, size: image.size)
        if let best = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), best.pixelsWide > 0 {
            r.size = NSSize(width: best.pixelsWide, height: best.pixelsHigh)
        }
        guard let cg = image.cgImage(forProposedRect: &r, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
