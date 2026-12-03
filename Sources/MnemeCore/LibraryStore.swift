import CryptoKit
import Foundation
import GRDB

/// A game in the user's library as the UI needs it, with catalog metadata when matched.
public struct LibraryEntry: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let title: String
    public let path: String
    public let kind: String      // app | executable | rom | stream | steam | heroic
    public let addedAt: Int64
    public let summary: String?
    public let year: Int?
    public let genres: String?
    public let developer: String?
    public let coverSHA: String?
    public let heroSHA: String?
    public let matchState: String?   // nil = no catalog match; auto | confirmed | override
    public let edited: Bool          // has local field edits
    public let favourite: Bool
    public var status: GameStatus? = nil
    public var statusAt: Int64? = nil    // when the status was set; for Finished, the finish date
    public var customArt = false        // a cover or hero the user chose
    public let lastPlayed: Int64?    // unix time of the most recent launch from Mneme
    public var playSeconds: Int64 = 0     // all finished sessions
    public var weekSeconds: Int64 = 0     // finished sessions that started in the last 7 days
    public let platform: String?     // nil: Mac app or executable; GamePlatform key; stream:<host>
    public let localCover: String?   // file path of art that came with the game

    public var isMatched: Bool { matchState != nil }
    /// An app or file on this Mac, as opposed to a game a launcher or a stream starts by link.
    public var isFile: Bool { ["app", "executable", "rom"].contains(kind) }
}

/// Fields a user can edit locally. Stored in `override`; a re-match or re-crawl never touches them.
public enum EditableField: String, CaseIterable, Sendable {
    case title, summary, year, genres, developer
}

/// Something found by dropping a file or folder.
public struct Candidate: Sendable, Hashable {
    public let url: URL
    public let kind: String          // app | executable | rom
    public let title: String
    public var platform: String? = nil
}

public struct AddResult: Sendable, Equatable {
    public var added = 0
    public var skipped = 0   // already in the library
    public var ignored = 0   // not an app, executable or ROM
}

public enum GameScanner {
    /// Dropped `.app` bundles, executables and ROMs are taken as they are. A folder is scanned
    /// recursively for `.app` bundles and ROMs whose system is known; loose executables are skipped
    /// (that would sweep up every helper binary and script), and so are disc images and archives
    /// outside a folder named after a system.
    public static func candidates(in url: URL, fileManager: FileManager = .default) -> [Candidate] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }

        if url.pathExtension == "app" && isDirectory.boolValue {
            return [Candidate(url: url, kind: "app", title: appTitle(url))]
        }
        if !isDirectory.boolValue {
            if let platform = GamePlatform.detect(url) { return [rom(url, platform)] }
            guard fileManager.isExecutableFile(atPath: url.path) else { return [] }
            return [Candidate(url: url, kind: "executable", title: url.deletingPathExtension().lastPathComponent)]
        }
        let walker = fileManager.enumerator(
            at: url, includingPropertiesForKeys: nil,
            options: [.skipsPackageDescendants, .skipsHiddenFiles])
        var found: [Candidate] = []
        while let item = walker?.nextObject() as? URL {
            if item.pathExtension == "app" {
                found.append(Candidate(url: item, kind: "app", title: appTitle(item)))
            } else if case .some(.some(let platform)) = GamePlatform.detect(item), !isDiscTrack(item) {
                found.append(rom(item, platform))
            }
        }
        return found
    }

    /// A .bin or .img next to a .cue or .gdi is one track of that disc, not a game of its own.
    /// Known gap: an .m3u playlist and the discs it lists are still added separately.
    static func isDiscTrack(_ file: URL) -> Bool {
        guard ["bin", "img"].contains(file.pathExtension.lowercased()) else { return false }
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []
        return siblings.contains { ["cue", "gdi"].contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// "Super Mario World (USA) [!].sfc" is shown as "Super Mario World" until a catalog match names it.
    static func rom(_ file: URL, _ platform: GamePlatform?) -> Candidate {
        let name = file.deletingPathExtension().lastPathComponent
        let title = name.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return Candidate(url: file, kind: "rom", title: title.isEmpty ? name : title, platform: platform?.key)
    }

    static func appTitle(_ app: URL) -> String {
        let info = Bundle(url: app)?.infoDictionary
        let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
        return name ?? app.deletingPathExtension().lastPathComponent
    }
}

public enum LibraryStore {
    /// `fromWatch`: a rescan of a watched folder, which leaves out games removed by hand. Adding by hand
    /// brings a removed game back.
    public static func add(urls: [URL], to pool: DatabasePool, fromWatch: Bool = false) throws -> AddResult {
        var result = AddResult()
        let now = Int64(Date().timeIntervalSince1970)
        // Scan before opening the write transaction: other writes (favourites, edits) wait on it.
        let scanned = urls.map { GameScanner.candidates(in: $0) }
        try pool.write { db in
            for found in scanned {
                if found.isEmpty { result.ignored += 1 }
                for candidate in found {
                    let path = candidate.url.standardizedFileURL.path
                    let exists = try Bool.fetchOne(
                        db, sql: "SELECT EXISTS(SELECT 1 FROM entry_file WHERE path = ?)", arguments: [path]) ?? false
                    if exists { result.skipped += 1; continue }
                    if fromWatch, try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM dismissed WHERE path = ?)",
                                                    arguments: [path]) == true { continue }
                    try db.execute(sql: "DELETE FROM dismissed WHERE path = ?", arguments: [path])
                    try insert(db, title: candidate.title, path: path, kind: candidate.kind,
                               platform: candidate.platform, cover: nil, at: now,
                               bookmark: try? candidate.url.bookmarkData())
                    result.added += 1
                }
            }
        }
        return result
    }

    private static func insert(_ db: Database, title: String, path: String, kind: String, platform: String?,
                               cover: String?, at time: Int64, bookmark: Data? = nil) throws {
        try db.execute(sql: "INSERT INTO entry(title, added_at, platform, local_cover) VALUES (?, ?, ?, ?)",
                       arguments: [title, time, platform, cover])
        try db.execute(sql: "INSERT INTO entry_file(entry_id, path, kind, bookmark) VALUES (?, ?, ?, ?)",
                       arguments: [db.lastInsertedRowID, path, kind, bookmark])
    }

    /// Follows games whose app or file moved or was renamed (a bookmark finds it on the same disk),
    /// so favourites, edits and play time stay. Files without a bookmark get one while they are in place.
    /// Returns how many were found at a new path.
    @discardableResult
    public static func relocateMoved(in pool: DatabasePool) throws -> Int {
        let files = try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, path, bookmark FROM entry_file WHERE kind IN ('app', 'executable', 'rom')")
                .map { (id: $0["id"] as Int64, path: $0["path"] as String, bookmark: $0["bookmark"] as Data?) }
        }
        var updates: [(id: Int64, path: String?, bookmark: Data)] = []
        for file in files {
            if FileManager.default.fileExists(atPath: file.path) {
                if file.bookmark == nil, let mark = try? URL(fileURLWithPath: file.path).bookmarkData() {
                    updates.append((file.id, nil, mark))
                }
                continue
            }
            guard let mark = file.bookmark else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: mark, options: [.withoutUI, .withoutMounting],
                                     bookmarkDataIsStale: &stale),
                  FileManager.default.fileExists(atPath: url.path),
                  !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { continue }
            updates.append((file.id, url.standardizedFileURL.path, (try? url.bookmarkData()) ?? mark))
        }
        var moved = 0
        try pool.write { db in
            for update in updates {
                if let path = update.path {
                    // Another entry may already hold the new path (added again by hand); keep that one.
                    guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM entry_file WHERE path = ?)",
                                            arguments: [path]) == false else { continue }
                    try db.execute(sql: "UPDATE entry_file SET path = ?, bookmark = ? WHERE id = ?",
                                   arguments: [path, update.bookmark, update.id])
                    moved += 1
                } else {
                    try db.execute(sql: "UPDATE entry_file SET bookmark = ? WHERE id = ?", arguments: [update.bookmark, update.id])
                }
            }
        }
        return moved
    }

    // MARK: Watched folders

    public static func watchedFolders(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT path FROM watch_folder ORDER BY path")
    }

    public static func setWatched(_ watched: Bool, folder: URL, in pool: DatabasePool) throws {
        let path = folder.standardizedFileURL.path
        try pool.write { db in
            try db.execute(sql: watched ? "INSERT OR IGNORE INTO watch_folder(path) VALUES (?)"
                                        : "DELETE FROM watch_folder WHERE path = ?", arguments: [path])
        }
    }

    /// Adds what is new in the watched folders. Folders that are not there (an unplugged disk) are skipped.
    public static func rescanWatched(in pool: DatabasePool) throws -> AddResult {
        let folders = try pool.read { try watchedFolders($0) }
            .filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        guard !folders.isEmpty else { return AddResult() }
        return try add(urls: folders, to: pool, fromWatch: true)
    }

    /// Adds games Moonlight knows that are not in the library yet and were not removed by hand.
    /// Existing entries keep their edits; only their box art is refreshed.
    public static func importStreams(_ games: [StreamGame], into pool: DatabasePool) throws -> AddResult {
        var result = AddResult()
        let now = Int64(Date().timeIntervalSince1970)
        try pool.write { db in
            for game in games {
                let address = game.address
                if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM dismissed WHERE path = ?)",
                                     arguments: [address.path]) == true { continue }
                if let id = try Int64.fetchOne(db, sql: "SELECT entry_id FROM entry_file WHERE path = ?",
                                               arguments: [address.path]) {
                    // Keeps the cover and the host's current name (a rename in Moonlight moves the games).
                    try db.execute(sql: "UPDATE entry SET local_cover = ?, platform = ? WHERE id = ?",
                                   arguments: [game.boxart?.path, address.platform, id])
                    result.skipped += 1
                    continue
                }
                try insert(db, title: game.name, path: address.path, kind: "stream", platform: address.platform,
                           cover: game.boxart?.path, at: now)
                result.added += 1
            }
        }
        return result
    }

    /// Adds games installed through the Steam client. A game whose app was already added by hand
    /// (a path inside its install folder) is left as it is, and a removed one stays removed.
    public static func importSteam(_ games: [InstalledSteamGame], into pool: DatabasePool) throws -> AddResult {
        try importLaunched(games.map { ($0.name, $0.path, $0.folder) }, kind: "steam", into: pool)
    }

    /// Adds GOG and Epic games installed through Heroic, the same way as Steam games.
    public static func importHeroic(_ games: [InstalledHeroicGame], into pool: DatabasePool) throws -> AddResult {
        try importLaunched(games.map { ($0.title, $0.path, $0.folder) }, kind: "heroic", into: pool)
    }

    /// Games a launcher starts by link (`steam://`, `heroic://`). A game whose app was already added by hand
    /// (a path inside its install folder) is left as it is, and a removed one stays removed.
    private static func importLaunched(_ games: [(title: String, path: String, folder: URL)], kind: String,
                                       into pool: DatabasePool) throws -> AddResult {
        var result = AddResult()
        let now = Int64(Date().timeIntervalSince1970)
        try pool.write { db in
            for game in games {
                let byHand = game.folder.path + "/"
                // install_path can be the folder or, for a native GOG Mac game, the .app itself.
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM dismissed WHERE path = ? OR path = ? OR instr(path, ?) = 1)
                        OR EXISTS(SELECT 1 FROM entry_file WHERE path = ? OR path = ? OR instr(path, ?) = 1)
                    """, arguments: [game.path, game.folder.path, byHand, game.path, game.folder.path, byHand]) == true {
                    result.skipped += 1
                    continue
                }
                try insert(db, title: game.title, path: game.path, kind: kind, platform: nil, cover: nil, at: now)
                result.added += 1
            }
        }
        return result
    }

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
                INSERT OR IGNORE INTO dismissed(path) SELECT path FROM entry_file WHERE entry_id = ?
                """, arguments: [entryID])
            try db.execute(sql: "DELETE FROM entry WHERE id = ?", arguments: [entryID])
        }
    }

    private static func edit(_ field: EditableField) -> String {
        "(SELECT value FROM override o WHERE o.entry_id = e.id AND o.field = '\(field.rawValue)')"
    }

    public static func entries(_ db: Database) throws -> [LibraryEntry] {
        try Row.fetchAll(db, sql: """
            SELECT e.id, COALESCE(\(edit(.title)), g.name, e.title) AS title, f.path, f.kind, e.added_at,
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
                id: row["id"], title: row["title"], path: row["path"], kind: row["kind"], addedAt: row["added_at"],
                summary: row["summary"], year: row["year"], genres: row["genres"], developer: row["developer"],
                coverSHA: row["cover"], heroSHA: row["hero"], matchState: row["match_state"], edited: row["edited"],
                favourite: row["favourite"], status: (row["status"] as String?).flatMap(GameStatus.init(rawValue:)),
                statusAt: row["status_at"], customArt: row["custom_art"], lastPlayed: row["last_played"],
                playSeconds: row["play_seconds"], weekSeconds: row["week_seconds"],
                platform: row["platform"], localCover: row["local_cover"])
        }
    }
}

/// A shelf of the user's own, and the games on it.
public struct GameCollection: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let name: String
    public let entries: Set<Int64>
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

/// Where a game stands in your backlog.
public enum GameStatus: String, CaseIterable, Sendable, Hashable {
    case playing, finished, dropped, wishlist

    public var name: String {
        switch self {
        case .playing: "Playing"
        case .finished: "Finished"
        case .dropped: "Dropped"
        case .wishlist: "Wishlist"
        }
    }
    public var symbol: String {
        switch self {
        case .playing: "play.circle"
        case .finished: "flag.checkered"
        case .dropped: "xmark.circle"
        case .wishlist: "star"
        }
    }
}
