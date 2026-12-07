// Wrapped Reader: the only part of iMessage Wrapped that can read your messages.
// Sandboxed with read-only access to Messages and Contacts and NO network entitlement,
// so macOS blocks it from connecting anywhere. It returns aggregate stats and exits when idle.
import Foundation

final class Reader: NSObject, ReaderProtocol {
    func makeStats(_ request: Data, reply: @escaping (Data?, String?) -> Void) {
        let req = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any] ?? [:]
        let home = realHome()
        var o = ExtractOptions(dbPath: home + "/Library/Messages/chat.db",
                               contactsDir: home + "/Library/Application Support/AddressBook",
                               withText: (req["withText"] as? Bool) ?? false,
                               photoEncoder: PhotoEncoder.dataURL)
        #if DEBUG
        // Development builds only: point at the fake fixtures instead of real data.
        if let db = req["db"] as? String { o.dbPath = db }
        if let c = req["contacts"] as? String { o.contactsDir = c }
        if let tz = req["tz"] as? String, let zone = TimeZone(identifier: tz) { o.timeZone = zone }
        if let now = req["now"] as? String {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = o.timeZone
            f.dateFormat = now.count > 10 ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd"
            o.now = f.date(from: now)
        }
        #endif
        do {
            reply(try extractStatsJSON(o), nil)
        } catch ExtractError.cannotOpenMessages {
            reply(nil, "access")
        } catch {
            reply(nil, "failed")
        }
    }

    func canRead(_ request: Data, reply: @escaping (Bool) -> Void) {
        var path = realHome() + "/Library/Messages/chat.db"
        #if DEBUG
        let req = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any] ?? [:]
        if let db = req["db"] as? String { path = db }
        #endif
        guard let db = try? DB.openReadOnly(path) else { reply(false); return }
        db.close()
        reply(true)
    }

    /// The real home folder (inside the sandbox, NSHomeDirectory() is the container).
    private func realHome() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: ReaderProtocol.self)
        c.exportedObject = Reader()
        c.resume()
        return true
    }
}

let listenerDelegate = ListenerDelegate()
let listener = NSXPCListener.service()
listener.delegate = listenerDelegate
listener.resume()
