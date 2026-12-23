import CryptoKit
import Foundation
import GRDB

public struct SyncReport: Sendable, Equatable {
    public var matched = 0
    public var noMatch = 0
    public var remainingAllowance: Int?
    public var stoppedEarly: String?
    /// Lookups that failed for another reason (a bad response, a game removed mid-sync); tried again next time.
    public var failed = 0
    /// ROMs not looked up because there is no TheGamesDB key.
    public var waitingForKey = 0
}

public enum RematchResult: Sendable, Equatable {
    case matched(String)
    case noMatch
    case keptManual   // the user picked this game by hand; automatic matching leaves it alone
    case notAsked     // the source to ask was unavailable (no TheGamesDB key for a ROM, Steam busy)
}

/// Looks up library entries that have no catalog match, writes what it finds into `catalog.db`
/// (reference data, art cache) and the match into `library.db`. Mac and streamed games try Steam first
/// and TheGamesDB second; ROMs use TheGamesDB only. Either source may be missing (no TheGamesDB key).
/// Catalog rows are written first so the library observation reads complete data when it fires.
public actor MetadataSync {
    private let service: (any TGDBService)?
    private let steam: (any SteamService)?
    private let catalog: DatabasePool
    private let library: DatabasePool
    private let artDirectory: URL
    private let pause: Duration
    private let stopBelow = 15   // keep a little of the monthly allowance for manual retries

    public init(service: (any TGDBService)?, steam: (any SteamService)?, catalog: DatabasePool, library: DatabasePool,
                artDirectory: URL, pause: Duration = .milliseconds(400)) {
        self.service = service; self.steam = steam; self.catalog = catalog; self.library = library
        self.artDirectory = artDirectory; self.pause = pause
    }

    /// Forget past misses so the next sync tries them again.
    public func retryMisses() async throws {
        try await library.write { try $0.execute(sql: "DELETE FROM lookup WHERE outcome = 'no_match'") }
    }

    /// Games only Steam was asked about (there was no TheGamesDB key): ask again now that there is one.
    public func forgetSteamOnlyMisses() async throws {
        try await library.write {
            try $0.execute(sql: "DELETE FROM lookup WHERE outcome = 'no_match' AND source = 'steam'")
        }
    }

    /// Sources that refused during this run (rate limit, allowance used) are not asked again until the next one.
    private var steamPaused = false
    private var tgdbPaused = false

    /// Listings for a person to choose from, never applied automatically: Steam (Mac and streamed games)
    /// and TheGamesDB (any platform, if there is a key). Exact titles come first, then the entry's own platforms.
    public func candidates(for query: String, platform: String? = nil) async throws -> [MatchCandidate] {
        // One source failing (a rate limit, a used-up allowance) still shows the other's results.
        var out: [MatchCandidate] = []
        var failure: (any Error)?
        if GamePlatform.isDesktop(platform), let steam {
            do { out += try await steam.search(query).map { MatchCandidate(listing: .steam($0)) } } catch { failure = error }
        }
        if let service {
            do {
                let search = try await service.games(named: query, platforms: nil)
                out += search.games.map { MatchCandidate(listing: .tgdb($0, search)) }
            } catch { failure = error }
        } else if out.isEmpty, failure == nil {
            throw TGDBError.noKey
        }
        if out.isEmpty, let failure { throw failure }
        let wanted = TitleMatcher.normalize(query)
        let preferred = GamePlatform.catalogPlatforms(platform)
        func rank(_ candidate: MatchCandidate) -> Int {
            let own: Bool
            switch candidate.listing {
            case .steam: own = true
            case .tgdb(let game, _): own = preferred.contains(game.platform)
            }
            return (TitleMatcher.normalize(candidate.title) == wanted ? 2 : 0) + (own ? 1 : 0)
        }
        return out.enumerated().sorted { (rank($0.element), -$0.offset) > (rank($1.element), -$1.offset) }.map(\.element)
    }

    /// Manual choice: stored as state `override`, replaces the old match and clears the old game's local edits.
    public func choose(_ candidate: MatchCandidate, for entryID: Int64) async throws {
        try prepare()
        let record: CatalogRecord
        switch candidate.listing {
        case .tgdb(let game, let search):
            record = try await self.record(game, search: search)
        case .steam(let hit):
            guard let steam, let game = try await steam.details(appID: hit.id) else { throw SteamError.badResponse }
            record = self.record(game)
        }
        try await save(record, entryID: entryID, manual: true)
    }

    /// Runs the automatic match again for one entry that already exists in the library.
    public func rematch(entryID: Int64) async throws -> RematchResult {
        let found: (title: String, state: String?, platform: String?, path: String)? = try await library.read { db in
            try Row.fetchOne(db, sql: """
                SELECT e.title, e.platform, (SELECT state FROM match WHERE entry_id = e.id) AS state,
                       (SELECT path FROM entry_file WHERE entry_id = e.id) AS path
                FROM entry e WHERE e.id = ?
                """, arguments: [entryID]).map { ($0["title"], $0["state"], $0["platform"], $0["path"]) }
        }
        guard let found else { return .noMatch }
        if found.state == "override" { return .keptManual }
        try prepare()
        steamPaused = false; tgdbPaused = false
        let outcome = try await apply(try await find(found.title, platform: found.platform, path: found.path), entryID: entryID,
                                      title: found.title, platform: found.platform)
        switch outcome {
        case .matched(let name): return .matched(name)
        case .missed: return .noMatch
        case .deferred: return .notAsked
        }
    }

    /// What one lookup found.
    private enum Found {
        case steam(SteamGame)
        case tgdb(TGDBGame, TGDBSearch)
        case miss(TGDBSearch, steam: [SteamHit])   // both searches, kept for Possible Matches
        case steamMiss([SteamHit])                 // Steam had nothing exact and there is no TheGamesDB key
        case deferred            // a source that should be asked refused this run; the entry stays pending
    }

    private enum Outcome { case matched(String), missed, deferred }

    /// Mac and streamed games: Steam first (an exact title, no allowance used), then TheGamesDB.
    /// Network errors are thrown; refusals pause that source for the rest of the run.
    private func find(_ title: String, platform: String?, path: String) async throws -> Found {
        // A game from the Steam client carries its app id: no title matching needed.
        if let appID = SteamLibrary.appID(path), let steam, !steamPaused {
            do {
                if let game = try await steam.details(appID: appID) { return .steam(game) }
            } catch SteamError.http(429) {
                steamPaused = true
                return .deferred
            }
        }
        let desktop = GamePlatform.isDesktop(platform)
        var steamHits: [SteamHit] = []
        if desktop, let steam {
            if steamPaused { return .deferred }
            do {
                steamHits = try await steam.search(title)
                if let game = try await steam.exactMatch(for: title, in: steamHits) { return .steam(game) }
            } catch SteamError.http(429) {
                steamPaused = true
                return .deferred
            }
        }
        guard service != nil else { return desktop && steam != nil ? .steamMiss(steamHits) : .deferred }
        if tgdbPaused { return .deferred }
        do {
            let (search, game) = try await lookUp(title, platforms: GamePlatform.catalogPlatforms(platform), filter: !desktop)
            return game.map { .tgdb($0, search) } ?? .miss(search, steam: steamHits)
        } catch TGDBError.quotaExhausted {
            tgdbPaused = true
            return .deferred
        }
    }

    /// Writes a found game as the entry's automatic match, or records the miss.
    private func apply(_ found: Found, entryID: Int64, title: String, platform: String?) async throws -> Outcome {
        switch found {
        case .steam(let game):
            try await save(record(game), entryID: entryID, foundFor: platform)
            return .matched(game.name)
        case .tgdb(let game, let search):
            try await save(try await record(game, search: search), entryID: entryID, foundFor: platform)
            return .matched(game.gameTitle)
        case .miss(let search, let steamHits):
            try await recordMiss(entryID, title: title, platform: platform, source: "tgdb", search: search, steamHits: steamHits,
                                 preferred: GamePlatform.catalogPlatforms(platform))
            return .missed
        case .steamMiss(let steamHits):
            // Asked again once a TheGamesDB key is saved (forgetSteamOnlyMisses), not on every launch.
            try await recordMiss(entryID, title: title, platform: platform, source: "steam", search: nil, steamHits: steamHits, preferred: [])
            return .missed
        case .deferred:
            return .deferred
        }
    }

    /// Searches by title; with no exact match and an edition suffix ("Metro Exodus Enhanced Edition"),
    /// searches once more for the base title. The returned search holds both result sets for suggestions.
    /// `filter` asks TheGamesDB for the platforms only (ROMs); otherwise every platform comes back for suggestions.
    private func lookUp(_ title: String, platforms: Set<Int>, filter: Bool) async throws -> (TGDBSearch, TGDBGame?) {
        guard let service else { throw TGDBError.noKey }
        let only = filter ? platforms : nil
        var search = try await service.games(named: title, platforms: only)
        if let game = TitleMatcher.best(for: title, in: search.games, platforms: platforms) { return (search, game) }
        guard let base = TitleMatcher.baseTitle(title) else { return (search, nil) }
        let more = try await service.games(named: base, platforms: only)
        search.games += more.games.filter { game in !search.games.contains { $0.id == game.id } }
        search.boxart.merge(more.boxart) { old, _ in old }
        search.platforms.merge(more.platforms) { old, _ in old }
        search.remaining = more.remaining ?? search.remaining
        return (search, TitleMatcher.best(for: base, in: more.games, platforms: platforms))
    }

    /// Steam games matched before the capsule fallback existed have no cover. The app asks for this once per launch.
    private func backfillSteamCovers() async {
        guard let steam else { return }
        let missing: [(id: Int64, steamID: Int)] = (try? await catalog.read { db in
            try Row.fetchAll(db, sql: """
                SELECT g.id, g.steam_id FROM game g WHERE g.steam_id IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM art a WHERE a.game_id = g.id AND a.kind = 'cover' AND a.sha256 IS NOT NULL)
                """).map { ($0["id"], $0["steam_id"]) }
        }) ?? []
        guard !missing.isEmpty, (try? prepare()) != nil else { return }
        for (gameID, steamID) in missing {
            let game: SteamGame
            do {
                guard let listed = try await steam.details(appID: steamID) else { continue }   // no longer in the store
                game = listed
            } catch { break }   // offline or rate limited
            let urls = record(game).art.first { $0.kind == "cover" }?.urls ?? []
            for url in urls {
                guard let sha = try? await cache(url, source: "steam") else { continue }
                try? await catalog.write { db in
                    try db.execute(sql: "INSERT INTO art(game_id, kind, url, sha256) VALUES (?, 'cover', ?, ?)",
                                   arguments: [gameID, url.absoluteString, sha])
                }
                // The library observation only fires on its own writes: touch the matches so the covers appear.
                try? await library.write { db in
                    try db.execute(sql: "UPDATE match SET confidence = confidence WHERE catalog_game_id = ?", arguments: [gameID])
                }
                break
            }
            try? await Task.sleep(for: pause)
        }
    }

    /// `repairCovers`: also ask Steam again for matched games without a cover.
    public func syncPending(repairCovers: Bool = true, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> SyncReport {
        if repairCovers { await backfillSteamCovers() }
        // A ROM whose system is not chosen yet waits: matching it against every platform would guess.
        // Without a TheGamesDB key ROMs wait too; only Steam is asked, and only about Mac and streamed games.
        let noKey = service == nil
        let waiting = try await library.read { try Self.waiting($0) }
        let pending = noKey ? waiting.filter { $0.kind != .rom } : waiting
        var report = SyncReport(waitingForKey: waiting.count - pending.count)
        guard !pending.isEmpty else { return report }
        try prepare()
        steamPaused = false; tgdbPaused = false

        for (index, listed) in pending.enumerated() {
            progress?(index, pending.count)
            // A sync takes minutes: the game may have been removed, matched by hand or given another system since.
            guard let entry = try await library.read({ try Self.waiting($0, id: listed.id).first }) else { continue }
            if let left = report.remainingAllowance, left < stopBelow, !tgdbPaused {
                tgdbPaused = true   // keep a little for manual retries; Steam goes on
                report.stoppedEarly = "TheGamesDB monthly allowance nearly used (\(left) left)."
            }
            do {
                let found = try await find(entry.title, platform: entry.platform, path: entry.path)
                switch found {
                case .tgdb(_, let search), .miss(let search, _):
                    report.remainingAllowance = search.remaining ?? report.remainingAllowance
                default: break
                }
                switch try await apply(found, entryID: entry.id, title: entry.title, platform: entry.platform) {
                case .matched: report.matched += 1
                case .missed: report.noMatch += 1
                case .deferred: continue   // nothing was asked; no pause needed
                }
            } catch is URLError {
                report.stoppedEarly = "Offline. Matching goes on next time."
                break
            } catch {
                report.failed += 1   // this entry stays pending; the rest go on
            }
            try await Task.sleep(for: pause)
        }
        if tgdbPaused, report.stoppedEarly == nil { report.stoppedEarly = TGDBError.quotaExhausted.localizedDescription }
        progress?(pending.count, pending.count)
        return report
    }

    private struct Waiting: Sendable { let id: Int64, title: String, platform: String?, kind: EntryKind, path: String }

    /// Games with no match and no recorded lookup, newest first; with `id`, that game if it still waits.
    private static func waiting(_ db: Database, id: Int64? = nil) throws -> [Waiting] {
        try Row.fetchAll(db, sql: """
            SELECT e.id, e.title, e.platform, f.kind, f.path FROM entry e JOIN entry_file f ON f.entry_id = e.id
            WHERE NOT EXISTS (SELECT 1 FROM lookup l WHERE l.entry_id = e.id)
              AND NOT EXISTS (SELECT 1 FROM match m WHERE m.entry_id = e.id)
              AND NOT (f.kind = 'rom' AND e.platform IS NULL)
              AND (? IS NULL OR e.id = ?)
            ORDER BY e.added_at DESC, e.id
            """, arguments: [id, id])
            .map { Waiting(id: $0["id"], title: $0["title"], platform: $0["platform"], kind: $0["kind"], path: $0["path"]) }
    }

    /// False when the game was removed or given another system while its lookup ran; the answer is then dropped.
    private static func isStill(on platform: String?, _ entryID: Int64, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM entry WHERE id = ? AND platform IS ?)",
                          arguments: [entryID, platform]) == true
    }

    // MARK: Steps

    private func prepare() throws {
        try FileManager.default.createDirectory(at: artDirectory, withIntermediateDirectories: true)
    }

    private func loadReferences() async throws -> TGDBReferences {
        let cached: [String: [Int: String]] = try await catalog.read { db in
            var out: [String: [Int: String]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT kind, id, name FROM source_ref WHERE source = 'tgdb'") {
                out[row["kind"], default: [:]][row["id"]] = row["name"]
            }
            return out
        }
        if !(cached["genre"] ?? [:]).isEmpty {
            return TGDBReferences(genres: cached["genre"] ?? [:], developers: cached["developer"] ?? [:])
        }
        guard let service else { throw TGDBError.noKey }
        let fresh = try await service.references()
        try await catalog.write { db in
            for (kind, names) in [("genre", fresh.genres), ("developer", fresh.developers)] {
                for (id, name) in names {
                    try db.execute(sql: "INSERT OR REPLACE INTO source_ref(source, kind, id, name) VALUES ('tgdb', ?, ?, ?)",
                                   arguments: [kind, id, name])
                }
            }
        }
        return fresh
    }

    /// A catalog game from either source, ready to be written.
    private struct CatalogRecord {
        let source: String            // tgdb | steam: the game is keyed by game.<source>_id
        let sourceID: Int
        let name: String
        let summary: String?
        let released: Int64?
        let genres: [String]
        let developers: [String]
        let platform: (id: Int, name: String)?   // TheGamesDB platform listing
        let art: [(kind: String, urls: [URL])]   // per kind, the first URL that downloads is kept
    }

    private func record(_ game: TGDBGame, search: TGDBSearch) async throws -> CatalogRecord {
        guard let service else { throw TGDBError.noKey }
        let references = try await loadReferences()
        let images = try await service.images(gameID: game.id)
        let coverFile = (search.boxart[game.id] ?? []).first { $0.side == "front" } ?? search.boxart[game.id]?.first
        let hero = images.images.first { $0.type == "fanart" } ?? images.images.first { $0.type == "screenshot" }
        return CatalogRecord(
            source: "tgdb", sourceID: game.id, name: game.gameTitle, summary: Self.clean(game.overview),
            released: Self.parseDate(game.releaseDate),
            genres: (game.genres ?? []).compactMap { references.genres[$0] },
            developers: (game.developers ?? []).compactMap { references.developers[$0] },
            platform: search.platforms[game.platform].map { (game.platform, $0) },
            art: [("cover", [coverFile.flatMap { URL(string: search.imageBase + $0.filename) }].compactMap { $0 }),
                  ("hero", [hero.flatMap { URL(string: images.imageBase + $0.filename) }].compactMap { $0 })])
    }

    private func record(_ game: SteamGame) -> CatalogRecord {
        CatalogRecord(source: "steam", sourceID: game.id, name: game.name, summary: game.summary, released: game.released,
                      genres: game.genres, developers: game.developers, platform: nil,
                      art: [("cover", [game.cover] + [game.capsule].compactMap { $0 }), ("hero", [game.hero] + [game.header].compactMap { $0 })])
    }

    /// `manual`: picked by a person. Otherwise the match was found for `platform` and applies only while the game is on it.
    private func save(_ record: CatalogRecord, entryID: Int64, manual: Bool = false, foundFor platform: String? = nil) async throws {
        // Art first (CDN downloads, not counted against any allowance). A kind with no working URL is skipped.
        var art: [(kind: String, url: String, sha: String)] = []
        for (kind, urls) in record.art {
            for url in urls {
                if let sha = try? await cache(url, source: record.source) { art.append((kind, url.absoluteString, sha)); break }
            }
        }
        let artRows = art
        let key = "\(record.source)_id"   // tgdb_id | steam_id, from the fixed source names above

        let catalogID: Int64 = try await catalog.write { db in
            try db.execute(sql: """
                INSERT INTO game(name, summary, first_release, \(key)) VALUES (?, ?, ?, ?)
                ON CONFLICT(\(key)) DO UPDATE SET name = excluded.name, summary = excluded.summary,
                                                  first_release = excluded.first_release
                """, arguments: [record.name, record.summary, record.released, record.sourceID])
            let id = try Int64.fetchOne(db, sql: "SELECT id FROM game WHERE \(key) = ?", arguments: [record.sourceID])!

            try db.execute(sql: "DELETE FROM game_genre WHERE game_id = ?", arguments: [id])
            for name in record.genres {
                try db.execute(sql: "INSERT OR IGNORE INTO genre(name) VALUES (?)", arguments: [name])
                try db.execute(sql: """
                    INSERT OR IGNORE INTO game_genre(game_id, genre_id)
                    SELECT ?, id FROM genre WHERE name = ?
                    """, arguments: [id, name])
            }
            try db.execute(sql: "DELETE FROM game_company WHERE game_id = ?", arguments: [id])
            for name in record.developers {
                try db.execute(sql: "INSERT OR IGNORE INTO company(name) VALUES (?)", arguments: [name])
                try db.execute(sql: """
                    INSERT OR IGNORE INTO game_company(game_id, company_id, role)
                    SELECT ?, id, 'developer' FROM company WHERE name = ?
                    """, arguments: [id, name])
            }
            if let platform = record.platform {
                try db.execute(sql: """
                    INSERT INTO platform(name, tgdb_id) VALUES (?, ?)
                    ON CONFLICT(tgdb_id) DO UPDATE SET name = excluded.name
                    """, arguments: [platform.name, platform.id])
                try db.execute(sql: """
                    INSERT OR REPLACE INTO game_platform(game_id, platform_id, release_date)
                    SELECT ?, id, ? FROM platform WHERE tgdb_id = ?
                    """, arguments: [id, record.released, platform.id])
            }
            // Replace only the kinds that downloaded, so a failed download does not lose the old art.
            for item in artRows {
                try db.execute(sql: "DELETE FROM art WHERE game_id = ? AND kind = ?", arguments: [id, item.kind])
            }
            for item in artRows {
                try db.execute(sql: "INSERT INTO art(game_id, kind, url, sha256) VALUES (?, ?, ?, ?)",
                               arguments: [id, item.kind, item.url, item.sha])
            }
            return id
        }

        try await library.write { db in
            if manual {
                try db.execute(sql: "DELETE FROM override WHERE entry_id = ?", arguments: [entryID])
            } else {
                // A game picked by hand while this lookup ran stays picked.
                guard try Self.isStill(on: platform, entryID, db),
                      try String.fetchOne(db, sql: "SELECT state FROM match WHERE entry_id = ?", arguments: [entryID]) != "override"
                else { return }
            }
            try db.execute(sql: "DELETE FROM suggestion WHERE entry_id = ?", arguments: [entryID])
            try db.execute(sql: """
                INSERT OR REPLACE INTO match(entry_id, catalog_game_id, confidence, method, state)
                VALUES (?, ?, 1.0, ?, ?)
                """, arguments: [entryID, catalogID, manual ? "manual" : "title", manual ? "override" : "auto"])
            try db.execute(sql: "INSERT OR REPLACE INTO lookup(entry_id, source, tried_at, outcome) VALUES (?, ?, ?, 'matched')",
                           arguments: [entryID, record.source, Int64(Date().timeIntervalSince1970)])
        }
    }

    /// A miss: remembered so it is not looked up again, plus the close titles both searches returned
    /// (Possible Matches). `source` names who was asked last, so a Steam-only miss can be retried with a key.
    private func recordMiss(_ entryID: Int64, title: String, platform: String?, source: String, search: TGDBSearch?, steamHits: [SteamHit],
                            preferred: Set<Int>) async throws {
        var close: [(score: Double, steam: Bool, row: [any DatabaseValueConvertible & Sendable])] = []
        if let search {
            for item in TitleMatcher.suggestions(for: title, in: search.games, preferring: preferred) {
                let cover = (search.boxart[item.game.id] ?? []).first { $0.side == "front" } ?? search.boxart[item.game.id]?.first
                let json = String(decoding: try JSONEncoder().encode(item.game), as: UTF8.self)
                close.append((item.score, false, ["tgdb", item.score, json, search.platforms[item.game.platform],
                                                  search.imageBase, cover?.filename]))
            }
        }
        for hit in steamHits {
            let score = TitleMatcher.similarity(title, hit.name)
            guard score >= 0.6 else { continue }
            let json = String(decoding: try JSONEncoder().encode(hit), as: UTF8.self)
            close.append((score, true, ["steam", score, json, "Steam", "", hit.image?.absoluteString]))
        }
        let rows = close.sorted { ($0.score, $0.steam ? 1 : 0) > ($1.score, $1.steam ? 1 : 0) }.prefix(5).map(\.row)
        try await library.write { db in
            guard try Self.isStill(on: platform, entryID, db) else { return }
            try db.execute(sql: "INSERT OR REPLACE INTO lookup(entry_id, source, tried_at, outcome) VALUES (?, ?, ?, 'no_match')",
                           arguments: [entryID, source, Int64(Date().timeIntervalSince1970)])
            try db.execute(sql: "DELETE FROM suggestion WHERE entry_id = ?", arguments: [entryID])
            for (rank, row) in rows.enumerated() {
                try db.execute(sql: """
                    INSERT INTO suggestion(entry_id, rank, source, score, game_json, platform_name, image_base, cover_file)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: StatementArguments([entryID, rank] + row))
            }
        }
    }


    /// Downloads once into `art/<sha256>.<ext>`; returns the hash.
    private func cache(_ url: URL, source: String) async throws -> String {
        let data: Data
        if source == "steam", let steam { data = try await steam.download(url) }
        else if let service { data = try await service.download(url) }
        else { throw TGDBError.noKey }
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = artDirectory.appendingPathComponent("\(sha).\(url.pathExtension.isEmpty ? "jpg" : url.pathExtension)")
        if !FileManager.default.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
        return sha
    }

    static func parseDate(_ text: String?) -> Int64? {
        guard let text, text.count >= 4, !text.hasPrefix("0000") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd", "yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: String(text.prefix(format.count))) { return Int64(date.timeIntervalSince1970) }
        }
        return nil
    }

    static func clean(_ overview: String?) -> String? {
        let text = overview?.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty ?? true) ? nil : text
    }
}
