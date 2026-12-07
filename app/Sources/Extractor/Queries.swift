// Read-only SQL against chat.db (port of extractor/queries.py). Every query is a SELECT.

/// Old databases stored seconds instead of nanoseconds; normalise both to ns. Used only for
/// all-time lookups: window filters compare the raw column so SQLite can use its date index.
let DATE_NS = "(CASE WHEN m.date > 100000000000000 THEN m.date ELSE m.date * 1000000000 END)"

/// Column availability differs across macOS versions; fall back to neutral values.
struct Schema {
    let retracted: String
    let emoji: String
    let itemType: String
    let audio: String
    let balloon: String
    let body: String
    let sticker: String

    init(_ db: DB) throws {
        let cols = try db.columns("message")
        retracted = cols.contains("date_retracted") ? "COALESCE(m.date_retracted, 0)" : "0"
        emoji = cols.contains("associated_message_emoji") ? "m.associated_message_emoji" : "NULL"
        itemType = cols.contains("item_type") ? "COALESCE(m.item_type, 0)" : "0"
        audio = cols.contains("is_audio_message") ? "COALESCE(m.is_audio_message, 0)" : "0"
        balloon = cols.contains("balloon_bundle_id") ? "m.balloon_bundle_id" : "NULL"
        body = cols.contains("attributedBody") ? "m.attributedBody" : "NULL"
        let attCols = try db.columns("attachment")
        sticker = attCols.contains("is_sticker") ? "COALESCE(a.is_sticker, 0)" : "0"
    }

    /// WHERE fragment: a real message (not a tapback, not a group event, not unsent).
    var normal: String {
        "COALESCE(m.associated_message_type, 0) = 0 AND \(itemType) = 0 AND \(retracted) = 0"
    }
}

enum Queries {
    /// handle ROWID -> id, in ROWID order.
    static func handles(_ db: DB) throws -> [(Int64, String?)] {
        try db.query("SELECT ROWID, id FROM handle").compactMap { row in
            guard let rowid = row[0].int else { return nil }
            return (rowid, row[1].text)
        }
    }

    struct Chat {
        let style: SQLValue
        let displayName: String
        let identifier: String
    }

    /// chat ROWID -> (style, display_name, chat_identifier)
    static func chats(_ db: DB) throws -> [Int64: Chat] {
        var out: [Int64: Chat] = [:]
        for row in try db.query("SELECT ROWID, style, display_name, chat_identifier FROM chat") {
            guard let id = row[0].int else { continue }
            out[id] = Chat(style: row[1], displayName: row[2].text ?? "", identifier: row[3].text ?? "")
        }
        return out
    }

    static func chatMembers(_ db: DB) throws -> [Int64: [Int64?]] {
        var out: [Int64: [Int64?]] = [:]
        for row in try db.query("SELECT chat_id, handle_id FROM chat_handle_join ORDER BY chat_id, ROWID") {
            guard let cid = row[0].int else { continue }
            out[cid, default: []].append(row[1].int)
        }
        return out
    }

    /// (rowid, date_ns, is_from_me, handle_id, chat_id, is_audio, balloon_bundle_id) for every
    /// counted message in [start, end). No text, no GUIDs.
    static func messages(_ db: DB, _ schema: Schema, _ startNs: Int64, _ endNs: Int64) throws -> [[SQLValue]] {
        let sql = """
            SELECT * FROM (
                SELECT m.ROWID AS id, m.date AS d, m.is_from_me, m.handle_id,
                       (SELECT MIN(cmj.chat_id) FROM chat_message_join cmj
                         WHERE cmj.message_id = m.ROWID) AS chat_id,
                       \(schema.audio), \(schema.balloon)
                FROM message m
                WHERE m.date >= ? AND m.date < ? AND \(schema.normal))
            WHERE chat_id IS NOT NULL
            ORDER BY d, id
            """
        return try db.query(sql, [startNs, endNs])
    }

    /// chat_id -> earliest counted message (ns, as SQLite returned it), over all time.
    static func earliestPerChat(_ db: DB, _ schema: Schema) throws -> [Int64: SQLValue] {
        let sql = """
            SELECT cmj.chat_id, MIN(\(DATE_NS))
            FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
            WHERE \(schema.normal) GROUP BY cmj.chat_id
            """
        var out: [Int64: SQLValue] = [:]
        for row in try db.query(sql) {
            if let cid = row[0].int { out[cid] = row[1] }
        }
        return out
    }

    /// (type, emoji, is_from_me, handle_id, chat_id, target_key, target_is_from_me).
    /// target_key is the reacted-to message's ROWID (or the raw guid if it isn't in the DB);
    /// it is used only for netting removals and never leaves this program.
    static func tapbacks(_ db: DB, _ schema: Schema, _ startNs: Int64, _ endNs: Int64) throws -> [[SQLValue]] {
        let targetGuid = """
            CASE
                    WHEN instr(m.associated_message_guid, '/') > 0
                        THEN substr(m.associated_message_guid, instr(m.associated_message_guid, '/') + 1)
                    WHEN instr(m.associated_message_guid, ':') > 0
                        THEN substr(m.associated_message_guid, instr(m.associated_message_guid, ':') + 1)
                    ELSE m.associated_message_guid END
            """
        let sql = """
            SELECT x.typ, x.emoji, x.is_from_me, x.handle_id, x.chat_id, COALESCE(t.ROWID, x.tg), t.is_from_me
            FROM (
                SELECT m.ROWID AS id, m.date AS d, m.associated_message_type AS typ, \(schema.emoji) AS emoji,
                       m.is_from_me, m.handle_id, \(targetGuid) AS tg,
                       (SELECT MIN(cmj.chat_id) FROM chat_message_join cmj
                         WHERE cmj.message_id = m.ROWID) AS chat_id
                FROM message m
                WHERE m.date >= ? AND m.date < ?
                  AND m.associated_message_type BETWEEN 2000 AND 3006 AND \(schema.retracted) = 0) x
            LEFT JOIN message t ON t.guid = x.tg
            WHERE x.chat_id IS NOT NULL
            ORDER BY x.d, x.id
            """
        return try db.query(sql, [startNs, endNs])
    }

    /// (is_from_me, handle_id, photos, videos) aggregated in SQL.
    static func attachmentCounts(_ db: DB, _ schema: Schema, _ startNs: Int64, _ endNs: Int64) throws -> [[SQLValue]] {
        let sql = """
            SELECT m.is_from_me, m.handle_id,
                   SUM(CASE WHEN a.mime_type LIKE 'image/%' AND \(schema.sticker) = 0 THEN 1 ELSE 0 END),
                   SUM(CASE WHEN a.mime_type LIKE 'video/%' THEN 1 ELSE 0 END)
            FROM message m
            JOIN message_attachment_join maj ON maj.message_id = m.ROWID
            JOIN attachment a ON a.ROWID = maj.attachment_id
            WHERE m.date >= ? AND m.date < ? AND \(schema.normal)
              AND EXISTS (SELECT 1 FROM chat_message_join cmj WHERE cmj.message_id = m.ROWID)
            GROUP BY m.is_from_me, m.handle_id
            """
        return try db.query(sql, [startNs, endNs])
    }

    /// Text mode only: (rowid, is_from_me, text, attributedBody) for counted messages,
    /// streamed so no more than one row of text is held at a time.
    static func texts(_ db: DB, _ schema: Schema, _ startNs: Int64, _ endNs: Int64,
                      _ body: ([SQLValue]) throws -> Void) throws {
        let sql = """
            SELECT m.ROWID, m.is_from_me, m.text, \(schema.body)
            FROM message m
            WHERE m.date >= ? AND m.date < ? AND \(schema.normal)
              AND EXISTS (SELECT 1 FROM chat_message_join cmj WHERE cmj.message_id = m.ROWID)
            """
        try db.each(sql, [startNs, endNs], body)
    }
}
