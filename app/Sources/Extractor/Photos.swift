// Contact photos, read-only, only for the few people the story shows. The bytes go to a
// caller-supplied encoder (the app shrinks them to a small JPEG); this file never decodes
// images itself, and without an encoder nothing here runs.
import Foundation

extension Contacts {
    /// The photo stored for one contact ("i:pk" key), as raw image bytes, or nil.
    /// macOS keeps contact photos in three ways; all are read-only lookups inside the
    /// AddressBook folder the record came from:
    ///   - ZTHUMBNAILIMAGEDATA / ZIMAGEDATA holding the image, usually behind a 0x01 byte
    ///     (Core Data's "stored inline" marker);
    ///   - the same columns holding 0x02 + a UUID: the image is a file in the store's
    ///     .AddressBook-v22_SUPPORT/_EXTERNAL_DATA folder;
    ///   - older contacts: a file in Images/ named after the contact's unique id.
    func photoData(_ key: String) -> Data? {
        let parts = key.split(separator: ":")
        guard parts.count == 2, let i = Int(parts[0]), let pk = Int64(parts[1]), i >= 0, i < dbPaths.count,
              let db = try? DB.openReadOnly(dbPaths[i]) else { return nil }
        defer { db.close() }
        let dir = (dbPaths[i] as NSString).deletingLastPathComponent
        guard let cols = try? db.columns("ZABCDRECORD") else { return nil }
        for col in ["ZTHUMBNAILIMAGEDATA", "ZIMAGEDATA"] where cols.contains(col) {
            guard let row = try? db.query("SELECT \(col) FROM ZABCDRECORD WHERE Z_PK = ?", [pk]).first,
                  case .blob(let b)? = row.first, !b.isEmpty else { continue }
            if let d = Self.unwrapBlob(b, dir: dir) { return d }
        }
        if cols.contains("ZUNIQUEID"),
           let row = try? db.query("SELECT ZUNIQUEID FROM ZABCDRECORD WHERE Z_PK = ?", [pk]).first,
           let uid = row.first?.text, let name = Self.safeName(String(uid.prefix(while: { $0 != ":" }))) {
            if let d = Self.readImage((dir as NSString).appendingPathComponent("Images/" + name)) { return d }
        }
        return nil
    }

    private static func unwrapBlob(_ b: [UInt8], dir: String) -> Data? {
        if looksLikeImage(b) { return Data(b) }
        if b[0] == 1, b.count > 1 {
            let rest = Array(b[1...])
            return looksLikeImage(rest) ? Data(rest) : nil
        }
        if b[0] == 2, b.count > 1 {
            let uuid = String(decoding: b[1...].prefix(while: { $0 != 0 }), as: UTF8.self)
            guard let name = safeName(uuid) else { return nil }
            return readImage((dir as NSString).appendingPathComponent(".AddressBook-v22_SUPPORT/_EXTERNAL_DATA/" + name))
        }
        return nil
    }

    /// Only plain file names made of letters, digits and dashes: nothing that could point elsewhere.
    private static func safeName(_ s: String) -> String? {
        guard !s.isEmpty, s.count <= 64, s.unicodeScalars.allSatisfy({ isAsciiLetter($0) || ("0"..."9").contains($0) || $0 == "-" })
        else { return nil }
        return s
    }

    private static func readImage(_ path: String) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? Int, size > 0, size <= 20_000_000,
              let d = FileManager.default.contents(atPath: path), looksLikeImage(Array(d.prefix(16))) else { return nil }
        return d
    }

    /// JPEG, PNG or HEIC, by their first bytes.
    private static func looksLikeImage(_ b: [UInt8]) -> Bool {
        if b.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return true }
        if b.count >= 8 && b[0..<8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true }
        if b.count >= 12 && b[4..<8].elementsEqual(Array("ftyp".utf8)) { return true }
        return false
    }
}
