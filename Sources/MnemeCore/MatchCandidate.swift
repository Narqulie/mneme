import Foundation
import GRDB

/// One possible catalog game for an entry, from Steam or TheGamesDB, with what a list row needs to show it.
public struct MatchCandidate: Identifiable, Sendable {
    public enum Listing: Sendable {
        case tgdb(TGDBGame, TGDBSearch)
        case steam(SteamHit)
    }
    let listing: Listing

    public var id: String {
        switch listing {
        case .tgdb(let game, _): "tgdb:\(game.id)"
        case .steam(let hit): "steam:\(hit.id)"
        }
    }
    public var title: String {
        switch listing {
        case .tgdb(let game, _): game.gameTitle
        case .steam(let hit): hit.name
        }
    }
    public var platform: String {
        switch listing {
        case .tgdb(let game, let search): search.platforms[game.platform] ?? "Unknown platform"
        case .steam: "Steam"
        }
    }
    public var year: Int? {
        guard case .tgdb(let game, _) = listing else { return nil }
        return game.releaseDate.flatMap { Int($0.prefix(4)) }.flatMap { $0 > 0 ? $0 : nil }
    }
    public var overview: String? {
        guard case .tgdb(let game, _) = listing else { return nil }
        return game.overview
    }
    public var coverURL: URL? {
        switch listing {
        case .tgdb(let game, let search):
            let art = search.boxart[game.id] ?? []
            return (art.first { $0.side == "front" } ?? art.first).flatMap { URL(string: search.imageBase + $0.filename) }
        case .steam(let hit): return hit.image
        }
    }
}

extension MetadataSync {
    /// Stored suggestions for an entry, best first. Picking one with `choose` costs one lookup.
    public static func suggestions(for entryID: Int64, in library: DatabasePool) throws -> [MatchCandidate] {
        try library.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM suggestion WHERE entry_id = ? ORDER BY rank", arguments: [entryID])
        }.compactMap { row in
            let json = Data((row["game_json"] as String).utf8)
            if row["source"] as String == "steam" {
                return (try? JSONDecoder().decode(SteamHit.self, from: json)).map { MatchCandidate(listing: .steam($0)) }
            }
            guard let game = try? JSONDecoder().decode(TGDBGame.self, from: json) else { return nil }
            let cover: String? = row["cover_file"]
            let search = TGDBSearch(
                games: [game], imageBase: row["image_base"],
                boxart: cover.map { [game.id: [TGDBImage(id: 0, type: "boxart", side: "front", filename: $0)]] } ?? [:],
                platforms: (row["platform_name"] as String?).map { [game.platform: $0] } ?? [:])
            return MatchCandidate(listing: .tgdb(game, search))
        }
    }
}
