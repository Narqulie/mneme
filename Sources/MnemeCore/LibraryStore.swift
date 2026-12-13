import CryptoKit
import Foundation
import GRDB






public enum LibraryStore {
    /// Sets the system of a ROM and forgets past lookups so it is matched again on that platform.
    public static func setPlatform(_ key: String, entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE entry SET platform = ? WHERE id = ?", arguments: [key, entryID])
            try db.execute(sql: "DELETE FROM lookup WHERE entry_id = ?", arguments: [entryID])
            try db.execute(sql: "DELETE FROM suggestion WHERE entry_id = ?", arguments: [entryID])
            try db.execute(sql: "DELETE FROM match WHERE entry_id = ? AND state != 'override'", arguments: [entryID])
        }
    }

    /// The emulator picked for each platform. Platforms without a pick use the first installed emulator.
    public static func emulatorChoices(_ db: Database) throws -> [String: Emulator] {
        var out: [String: Emulator] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT platform, choice FROM emulator") {
            if let emulator = try? JSONDecoder().decode(Emulator.self, from: Data((row["choice"] as String).utf8)) {
                out[row["platform"]] = emulator
            }
        }
        return out
    }

    public static func setEmulator(_ emulator: Emulator, for platform: String, in pool: DatabasePool) throws {
        let json = String(decoding: try JSONEncoder().encode(emulator), as: UTF8.self)
        try pool.write {
            try $0.execute(sql: "INSERT OR REPLACE INTO emulator(platform, choice) VALUES (?, ?)", arguments: [platform, json])
        }
    }

    /// Sets (non-nil) or clears (nil) local edits for one entry. Clearing returns the field to the catalog value.
    public static func setEdits(_ changes: [EditableField: String?], entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { db in
            for (field, value) in changes {
                if let value {
                    try db.execute(sql: "INSERT OR REPLACE INTO override(entry_id, field, value) VALUES (?, ?, ?)",
                                   arguments: [entryID, field.rawValue, value])
                } else {
                    try db.execute(sql: "DELETE FROM override WHERE entry_id = ? AND field = ?",
                                   arguments: [entryID, field.rawValue])
                }
            }
        }
    }

    public static func resetEdits(entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM override WHERE entry_id = ?", arguments: [entryID]) }
    }

    /// Drops the catalog match and keeps the game out of automatic matching until Match Games Again.
    public static func removeMatch(entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM match WHERE entry_id = ?", arguments: [entryID])   // local edits stay
            try db.execute(sql: "INSERT OR REPLACE INTO lookup(entry_id, source, tried_at, outcome) VALUES (?, 'manual', ?, 'no_match')",
                           arguments: [entryID, Int64(Date().timeIntervalSince1970)])
        }
    }

    /// Sets or clears (nil) a game's backlog status, stamped with the time.
    public static func setStatus(_ status: GameStatus?, entryID: Int64, at time: Date = Date(), in pool: DatabasePool) throws {
        try pool.write {
            try $0.execute(sql: "UPDATE entry SET status = ?, status_at = ? WHERE id = ?",
                           arguments: [status?.rawValue, status.map { _ in Int64(time.timeIntervalSince1970) }, entryID])
        }
    }

    /// Starting a game with no status, or one on the wishlist, marks it Playing.
    public static func markPlayingIfNew(entryID: Int64, in pool: DatabasePool) throws {
        try pool.write {
            try $0.execute(sql: """
                UPDATE entry SET status = 'playing', status_at = ? WHERE id = ? AND (status IS NULL OR status = 'wishlist')
                """, arguments: [Int64(Date().timeIntervalSince1970), entryID])
        }
    }

    /// Stores an image as the game's own cover or hero, in the shared art cache (`<sha256>.<ext>`).
    public static func setCustomArt(_ data: Data, ext: String, kind: ArtKind, entryID: Int64,
                                    artDirectory: URL, in pool: DatabasePool) throws {
        try FileManager.default.createDirectory(at: artDirectory, withIntermediateDirectories: true)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = artDirectory.appendingPathComponent("\(sha).\(ext.isEmpty ? "png" : ext.lowercased())")
        if !FileManager.default.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
        try pool.write {
            try $0.execute(sql: "INSERT OR REPLACE INTO custom_art(entry_id, kind, sha256) VALUES (?, ?, ?)",
                           arguments: [entryID, kind.rawValue, sha])
        }
    }

    /// Back to the catalog's art.
    public static func clearCustomArt(entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM custom_art WHERE entry_id = ?", arguments: [entryID]) }
    }

    public static func setFavourite(_ favourite: Bool, entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "UPDATE entry SET favourite = ? WHERE id = ?", arguments: [favourite, entryID]) }
    }

    /// Starts a session and returns its id, for `endSession` when the game's app quits.
    @discardableResult
    public static func recordLaunch(entryID: Int64, at time: Date = Date(), in pool: DatabasePool) throws -> Int64 {
        try pool.write {
            try $0.execute(sql: "INSERT INTO session(entry_id, started_at) VALUES (?, ?)",
                           arguments: [entryID, Int64(time.timeIntervalSince1970)])
            return $0.lastInsertedRowID
        }
    }

    /// Ends open sessions. Only finished sessions count towards play time.
    public static func endSessions(_ ids: [Int64], at time: Date = Date(), in pool: DatabasePool) throws {
        guard !ids.isEmpty else { return }
        try pool.write { db in
            for id in ids {
                try db.execute(sql: "UPDATE session SET ended_at = ? WHERE id = ? AND ended_at IS NULL",
                               arguments: [Int64(time.timeIntervalSince1970), id])
            }
        }
    }

    /// Takes the game out of the library: its file entry, match, edits, lookups and launches
    /// (all cascade). The app or file on disk is never touched, and the catalog cache stays for
    /// the next time the game is added.
    public static func remove(entryID: Int64, in pool: DatabasePool) throws {
        try pool.write { db in
            // A streamed, Steam or watched-folder game would come back with the next import or rescan;
            // remember it was removed. Adding it again by hand clears this.
            try db.execute(sql: """
                INSERT OR REPLACE INTO dismissed(path, title)
                SELECT f.path, COALESCE(\(edit(.title)), e.title)
                FROM entry_file f JOIN entry e ON e.id = f.entry_id WHERE f.entry_id = ?
                """, arguments: [entryID])
            try db.execute(sql: "DELETE FROM entry WHERE id = ?", arguments: [entryID])
        }
    }

    /// Games removed by hand that can still be brought back, by name. A file that is gone cannot be.
    public static func removed(_ db: Database) throws -> [RemovedGame] {
        try Row.fetchAll(db, sql: "SELECT path, title FROM dismissed").map { RemovedGame(path: $0["path"], title: $0["title"]) }
            .filter { !$0.isFile || FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Lets imports and rescans bring a removed game back. The caller adds it.
    public static func restore(path: String, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM dismissed WHERE path = ?", arguments: [path]) }
    }

    private static func edit(_ field: EditableField) -> String {
        "(SELECT value FROM override o WHERE o.entry_id = e.id AND o.field = '\(field.rawValue)')"
    }

    public static func entries(_ db: Database) throws -> [LibraryEntry] {
        try Row.fetchAll(db, sql: """
            SELECT e.id, COALESCE(\(edit(.title)), g.name, e.title) AS title, f.path, f.kind,
                   COALESCE(\(edit(.summary)), g.summary) AS summary,
                   COALESCE(CAST(\(edit(.year)) AS INTEGER),
                            CAST(strftime('%Y', g.first_release, 'unixepoch') AS INTEGER)) AS year,
                   COALESCE(\(edit(.genres)),
                            (SELECT group_concat(ge.name, ', ') FROM catalog.game_genre gg
                               JOIN catalog.genre ge ON ge.id = gg.genre_id WHERE gg.game_id = g.id)) AS genres,
                   COALESCE(\(edit(.developer)),
                            (SELECT group_concat(c.name, ', ') FROM catalog.game_company gc
                               JOIN catalog.company c ON c.id = gc.company_id
                               WHERE gc.game_id = g.id AND gc.role = 'developer')) AS developer,
                   COALESCE((SELECT sha256 FROM custom_art c WHERE c.entry_id = e.id AND c.kind = 'cover'),
                            (SELECT sha256 FROM catalog.art a WHERE a.game_id = g.id AND a.kind = 'cover'
                               AND a.sha256 IS NOT NULL ORDER BY a.id LIMIT 1)) AS cover,
                   COALESCE((SELECT sha256 FROM custom_art c WHERE c.entry_id = e.id AND c.kind = 'hero'),
                            (SELECT sha256 FROM catalog.art a WHERE a.game_id = g.id AND a.kind = 'hero'
                               AND a.sha256 IS NOT NULL ORDER BY a.id LIMIT 1)) AS hero,
                   EXISTS(SELECT 1 FROM custom_art c WHERE c.entry_id = e.id) AS custom_art,
                   m.state AS match_state,
                   EXISTS(SELECT 1 FROM override o WHERE o.entry_id = e.id) AS edited,
                   e.favourite, e.status, e.status_at,
                   (SELECT MAX(s.started_at) FROM session s WHERE s.entry_id = e.id) AS last_played,
                   (SELECT COALESCE(SUM(s.ended_at - s.started_at), 0) FROM session s
                      WHERE s.entry_id = e.id AND s.ended_at IS NOT NULL) AS play_seconds,
                   (SELECT COALESCE(SUM(s.ended_at - s.started_at), 0) FROM session s
                      WHERE s.entry_id = e.id AND s.ended_at IS NOT NULL
                        AND s.started_at >= CAST(strftime('%s', 'now') AS INTEGER) - 604800) AS week_seconds,
                   e.platform, e.local_cover
            FROM entry e
            JOIN entry_file f ON f.entry_id = e.id
            LEFT JOIN match m ON m.entry_id = e.id
            LEFT JOIN catalog.game g ON g.id = m.catalog_game_id
            ORDER BY title COLLATE NOCASE
            """).map { row in
            LibraryEntry(
                id: row["id"], title: row["title"], path: row["path"], kind: row["kind"],
                summary: row["summary"], year: row["year"], genres: row["genres"], developer: row["developer"],
                coverSHA: row["cover"], heroSHA: row["hero"], matchState: row["match_state"], edited: row["edited"],
                favourite: row["favourite"], status: (row["status"] as String?).flatMap(GameStatus.init(rawValue:)),
                statusAt: row["status_at"], customArt: row["custom_art"], lastPlayed: row["last_played"],
                playSeconds: row["play_seconds"], weekSeconds: row["week_seconds"],
                platform: row["platform"], localCover: row["local_cover"])
        }
    }
}


extension LibraryStore {
    public static func collections(_ db: Database) throws -> [GameCollection] {
        let members = try Row.fetchAll(db, sql: "SELECT collection_id, entry_id FROM collection_entry")
        let byCollection = Dictionary(grouping: members, by: { $0["collection_id"] as Int64 })
        return try Row.fetchAll(db, sql: "SELECT id, name FROM collection ORDER BY name COLLATE NOCASE").map { row in
            let id: Int64 = row["id"]
            return GameCollection(id: id, name: row["name"], entries: Set((byCollection[id] ?? []).map { $0["entry_id"] }))
        }
    }

    /// Creates a collection, optionally with a first game in it, and returns its id.
    @discardableResult
    public static func createCollection(_ name: String, adding entryID: Int64? = nil, in pool: DatabasePool) throws -> Int64 {
        try pool.write { db in
            try db.execute(sql: "INSERT INTO collection(name, created_at) VALUES (?, ?)",
                           arguments: [name, Int64(Date().timeIntervalSince1970)])
            let id = db.lastInsertedRowID
            if let entryID {
                try db.execute(sql: "INSERT INTO collection_entry(collection_id, entry_id) VALUES (?, ?)", arguments: [id, entryID])
            }
            return id
        }
    }

    public static func renameCollection(_ id: Int64, to name: String, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "UPDATE collection SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    /// Deletes the shelf only; the games stay in the library.
    public static func deleteCollection(_ id: Int64, in pool: DatabasePool) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM collection WHERE id = ?", arguments: [id]) }
    }

    public static func setMember(_ member: Bool, entryID: Int64, collectionID: Int64, in pool: DatabasePool) throws {
        try pool.write { db in
            try db.execute(sql: member
                ? "INSERT OR IGNORE INTO collection_entry(collection_id, entry_id) VALUES (?, ?)"
                : "DELETE FROM collection_entry WHERE collection_id = ? AND entry_id = ?",
                arguments: [collectionID, entryID])
        }
    }
}

extension LibraryStore {
    /// The game a `mneme://` link names: the exact title, then the title compared the way matching does,
    /// then the only title starting with it, then an entry id. Nil when the key is empty or ambiguous.
    public static func pick(_ key: String, in entries: [LibraryEntry]) -> LibraryEntry? {
        let key = key.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        if let exact = entries.first(where: { $0.title.localizedCaseInsensitiveCompare(key) == .orderedSame }) { return exact }
        let wanted = TitleMatcher.normalize(key)
        if !wanted.isEmpty {
            if let same = entries.first(where: { TitleMatcher.normalize($0.title) == wanted }) { return same }
            let starting = entries.filter { TitleMatcher.normalize($0.title).hasPrefix(wanted) }
            if starting.count == 1 { return starting[0] }
        }
        return Int64(key).flatMap { id in entries.first { $0.id == id } }
    }
}

