import Foundation

/// The app is two processes with two different sandboxes:
///   • iMessage Wrapped (the window) can't read Messages or Contacts at all.
///   • Wrapped Reader (an XPC service inside the app) can read those two folders,
///     read-only, and has no network access of any kind.
/// The reader hands back only the finished stats JSON (counts and totals).
let readerServiceName = "app.wrapped.imessage.reader"

@objc protocol ReaderProtocol {
    /// `request` is JSON: {"withText": Bool} (development builds may add fixture paths).
    /// Replies with the stats JSON, or nil and an error code: "access" when macOS denied
    /// access to Messages, otherwise "failed".
    func makeStats(_ request: Data, reply: @escaping (Data?, String?) -> Void)

    /// Cheap check used while waiting for Full Disk Access: can Messages be opened yet?
    func canRead(_ request: Data, reply: @escaping (Bool) -> Void)
}
