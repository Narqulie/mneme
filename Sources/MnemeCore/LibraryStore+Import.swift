import Foundation
import GRDB

/// Adding games: dropped files, watched folders, Moonlight, Steam and Heroic; following moved files.
extension LibraryStore {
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

    private static func insert(_ db: Database, title: String, path: String, kind: EntryKind, platform: String?,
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
                try insert(db, title: game.name, path: address.path, kind: .stream, platform: address.platform,
                           cover: game.boxart?.path, at: now)
                result.added += 1
            }
        }
        return result
    }

    /// Adds games installed through the Steam client. A game whose app was already added by hand
    /// (a path inside its install folder) is left as it is, and a removed one stays removed.
    public static func importSteam(_ games: [InstalledSteamGame], into pool: DatabasePool) throws -> AddResult {
        try importLaunched(games.map { ($0.name, $0.path, $0.folder) }, kind: .steam, into: pool)
    }

    /// Adds GOG and Epic games installed through Heroic, the same way as Steam games.
    public static func importHeroic(_ games: [InstalledHeroicGame], into pool: DatabasePool) throws -> AddResult {
        try importLaunched(games.map { ($0.title, $0.path, $0.folder) }, kind: .heroic, into: pool)
    }

    /// Games a launcher starts by link (`steam://`, `heroic://`). A game whose app was already added by hand
    /// (a path inside its install folder) is left as it is, and a removed one stays removed.
    private static func importLaunched(_ games: [(title: String, path: String, folder: URL)], kind: EntryKind,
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
}
