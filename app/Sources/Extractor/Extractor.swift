// iMessage Wrapped extractor, Swift port of extractor/wrapped.py.
//
// Reads chat.db and the AddressBook strictly read-only, works out the totals described in
// METRICS.md, and returns them as JSON. Foundation + the system SQLite only; no network APIs.
import Foundation

public struct ExtractOptions {
    public var dbPath: String          // e.g. ("~/Library/Messages/chat.db" as NSString).expandingTildeInPath
    public var contactsDir: String
    public var year: Int?              // nil = year of `now`
    public var withText: Bool
    public var now: Date?              // nil = Date()
    public var timeZone: TimeZone      // default TimeZone.current
    /// Turns a contact photo's raw bytes into a data: URL for the page (nil = skip it).
    /// Leave nil for no photos; the output is then exactly the Python's.
    public var photoEncoder: ((Data) -> String?)?

    public init(dbPath: String, contactsDir: String, year: Int? = nil, withText: Bool = false,
                now: Date? = nil, timeZone: TimeZone = .current, photoEncoder: ((Data) -> String?)? = nil) {
        self.photoEncoder = photoEncoder
        self.dbPath = dbPath
        self.contactsDir = contactsDir
        self.year = year
        self.withText = withText
        self.now = now
        self.timeZone = timeZone
    }
}

public enum ExtractError: Error {
    /// chat.db couldn't be opened (usually: no Full Disk Access).
    case cannotOpenMessages(path: String)
}

/// UTF-8 JSON, same shape and values as `wrapped.py --out` (formatted the same way too).
public func extractStatsJSON(_ options: ExtractOptions) throws -> Data {
    let now = ZDT.fromDate(options.now ?? Date(), tz: options.timeZone)
    return Data((jsonDumps(try extractStats(options, now: now)) + "\n").utf8)
}

/// Shared by the public API and the test CLI, which passes `now` as a wall-clock time so a
/// --now inside a skipped or repeated hour behaves exactly like Python's datetime.
/// `tzName` overrides meta.timezone (the CLI reports the --tz name as given, like wrapped.py;
/// Foundation reports "UTC" as "GMT").
func extractStats(_ options: ExtractOptions, now: ZDT, tzName: String? = nil) throws -> J {
    let tz = options.timeZone
    let year = (options.year ?? 0) != 0 ? options.year! : now.year     // `args.year or now.year`
    let dbPath = (options.dbPath as NSString).expandingTildeInPath
    let db: DB
    do {
        db = try DB.openReadOnly(dbPath)
    } catch {
        throw ExtractError.cannotOpenMessages(path: dbPath)
    }
    defer { db.close() }
    let contacts = Contacts.load(options.contactsDir)
    let photo: ((String) -> String?)? = options.photoEncoder.map { enc in { key in contacts.photoData(key).flatMap(enc) } }
    return try computeStats(db: db, contacts: contacts, year: year, now: now, tz: tz,
                            tzName: tzName ?? tz.identifier, withText: options.withText, photo: photo)
}

/// Total message count in a stats document (for the CLI's summary line).
func totalMessages(_ stats: J) -> Int {
    guard case .obj(let top) = stats, let totals = top.first(where: { $0.0 == "totals" })?.1,
          case .obj(let fields) = totals, let t = fields.first(where: { $0.0 == "total" })?.1,
          case .int(let n) = t else { return 0 }
    return n
}
