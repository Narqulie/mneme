import Foundation
import GRDB
import Testing
@testable import MnemeCore

/// Canned TheGamesDB, counting calls so quota behaviour is visible.
final class StubService: TGDBService, @unchecked Sendable {
    var searches: [String: TGDBSearch] = [:]
    private(set) var searchCalls: [String] = []
    private(set) var referenceCalls = 0

    private(set) var platformFilters: [Set<Int>?] = []
    var failure: (any Error)?
    var onSearch: (String) throws -> Void = { _ in }
    func games(named name: String, platforms: Set<Int>?) async throws -> TGDBSearch {
        if let failure { throw failure }
        platformFilters.append(platforms)
        searchCalls.append(name)
        try onSearch(name)
        return searches[name] ?? TGDBSearch(games: [], imageBase: "https://cdn.test/", boxart: [:], platforms: [:], remaining: 900)
    }
    func images(gameID: Int) async throws -> TGDBImages {
        TGDBImages(imageBase: "https://cdn.test/h/", images: [
            .init(id: 1, type: "screenshot", filename: "screenshot/1.jpg"),
            .init(id: 2, type: "fanart", filename: "fanart/1.jpg"),
        ])
    }
    func references() async throws -> TGDBReferences {
        referenceCalls += 1
        return TGDBReferences(genres: [1: "Action", 2: "Adventure"], developers: [8346: "Supergiant Games"])
    }
    func download(_ url: URL) async throws -> Data { Data("img:\(url.lastPathComponent)".utf8) }
}

@Suite struct MetadataSyncTests {
    func setUp() throws -> (catalog: DatabasePool, library: DatabasePool, art: URL) {
        let dir = testFolder()
        let catalog = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let library = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"),
                                               catalogURL: dir.appendingPathComponent("catalog.db"))
        return (catalog, library, dir.appendingPathComponent("art"))
    }

    func addEntry(_ pool: DatabasePool, _ title: String) throws {
        try pool.write { db in
            try db.execute(sql: "INSERT INTO entry(title, added_at) VALUES (?, 0)", arguments: [title])
            try db.execute(sql: "INSERT INTO entry_file(entry_id, path, kind) VALUES (last_insert_rowid(), ?, 'app')",
                           arguments: ["/Applications/\(title).app"])
        }
    }

    func hades() -> TGDBSearch {
        TGDBSearch(
            games: [
                .init(id: 78214, gameTitle: "Hades", releaseDate: "1985-01-01", platform: 40, overview: "", genres: [15]),
                .init(id: 76482, gameTitle: "Hades", releaseDate: "2020-09-17", platform: 1,
                      overview: "Defy the god of the dead.\r\nHack and slash.", developers: [8346],
                      genres: [1, 2]),
            ],
            imageBase: "https://cdn.test/b/",
            boxart: [76482: [.init(id: 5, type: "boxart", side: "front", filename: "boxart/front/76482-1.jpg")]],
            platforms: [1: "PC", 40: "Commodore 64"], remaining: 900)
    }

    @Test func normalisesRealMessyTitles() {
        #expect(TitleMatcher.normalize("The Legend of Zelda (USA) [!]") == "legend of zelda")
        #expect(TitleMatcher.normalize("Pokémon Emerald") == "pokemon emerald")
        #expect(TitleMatcher.normalize("Final Fantasy VII") == "final fantasy 7")
        #expect(TitleMatcher.normalize("Baldur’s Gate 3") == TitleMatcher.normalize("Baldurs Gate III"))
    }

    @Test func matcherPrefersMacThenPCThenDescribed_andRejectsNearMisses() {
        let games: [TGDBGame] = [
            .init(id: 1, gameTitle: "Hades II", platform: 1, overview: "x"),
            .init(id: 2, gameTitle: "Hades", platform: 4971, overview: "switch"),
            .init(id: 3, gameTitle: "Hades", platform: 1, overview: ""),
            .init(id: 4, gameTitle: "Hades", platform: 37, overview: ""),
        ]
        #expect(TitleMatcher.best(for: "Hades", in: games)?.id == 4)
        #expect(TitleMatcher.best(for: "Hades", in: Array(games.prefix(3)))?.id == 3)
        // A Switch-only "Hades" is not a match for a Mac app.
        #expect(TitleMatcher.best(for: "Hades", in: [games[1]]) == nil)
        #expect(TitleMatcher.best(for: "Hades Remastered", in: games) == nil)
    }

    @Test func syncStoresCatalogRowsArtAndMatch_thenEntryReadsThemBack() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Hades")
        let stub = StubService()
        stub.searches["Hades"] = hades()
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        let report = try await sync.syncPending()
        #expect(report.matched == 1 && report.noMatch == 0)

        let entry = try await library.read { try LibraryStore.entries($0) }.first
        #expect(entry?.title == "Hades")
        #expect(entry?.summary == "Defy the god of the dead.\nHack and slash.")
        #expect(entry?.genres?.contains("Action") == true && entry?.genres?.contains("Adventure") == true)
        #expect(entry?.developer == "Supergiant Games")
        #expect(entry?.year == 2020)
        #expect(entry?.matchState == "auto" && entry?.edited == false)
        let cover = try #require(entry?.coverSHA)
        let hero = try #require(entry?.heroSHA)
        #expect(FileManager.default.fileExists(atPath: art.appendingPathComponent("\(cover).jpg").path))
        #expect(cover != hero)   // fanart chosen over screenshot, distinct bytes
    }

    @Test func missIsRecordedAndNotRetriedUntilAsked() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Calculator")
        let stub = StubService()
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        #expect(try await sync.syncPending().noMatch == 1)
        #expect(try await sync.syncPending() == SyncReport())          // nothing pending: no request
        #expect(stub.searchCalls == ["Calculator"])

        try await sync.retryMisses()
        #expect(try await sync.syncPending().noMatch == 1)
        #expect(stub.searchCalls == ["Calculator", "Calculator"])
        #expect(stub.referenceCalls == 0)                               // fetched only to write a match
    }

    @Test func stopsWhenAllowanceIsNearlyGone() async throws {
        let (catalog, library, art) = try setUp()
        for title in ["A Game", "B Game", "C Game"] { try addEntry(library, title) }
        let stub = StubService()
        for title in ["A Game", "B Game", "C Game"] {
            stub.searches[title] = TGDBSearch(games: [], imageBase: "", boxart: [:], platforms: [:], remaining: 10)
        }
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        let report = try await sync.syncPending()
        #expect(stub.searchCalls.count == 1)
        #expect(report.stoppedEarly != nil)
    }

    /// The person goes on using the library while a sync works through it.
    @Test func aSyncFollowsChangesMadeWhileItRuns() async throws {
        let (catalog, library, art) = try setUp()
        let ids = try await library.write { db in
            try ["First", "Tetris", "Removed"].enumerated().map { order, title in
                try db.execute(sql: "INSERT INTO entry(title, added_at, platform) VALUES (?, ?, 'snes')", arguments: [title, 10 - order])
                let id = db.lastInsertedRowID
                try db.execute(sql: "INSERT INTO entry_file(entry_id, path, kind) VALUES (?, ?, 'rom')", arguments: [id, "/roms/\(title).zip"])
                return id
            }
        }
        let stub = StubService()
        stub.searches["Tetris"] = TGDBSearch(
            games: [.init(id: 1, gameTitle: "Tetris", platform: 4, overview: "Game Boy"),
                    .init(id: 2, gameTitle: "Tetris", platform: 6, overview: "SNES"),
                    .init(id: 3, gameTitle: "Tetris", platform: 5, overview: "Advance")],
            imageBase: "https://cdn.test/", boxart: [:], platforms: [:], remaining: 900)
        var searches = 0
        stub.onSearch = { title in
            if title == "First" {                       // before Tetris is asked about
                try LibraryStore.setPlatform("gb", entryID: ids[1], in: library)
                try LibraryStore.remove(entryID: ids[2], in: library)
            } else if title == "Tetris" {               // and while it is
                searches += 1
                if searches == 1 { try LibraryStore.setPlatform("gba", entryID: ids[1], in: library) }
            }
        }
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        _ = try await sync.syncPending()
        #expect(!stub.searchCalls.contains("Removed"))
        #expect(try entry(library, "Tetris").summary == nil)      // the Game Boy answer came too late
        _ = try await sync.syncPending()
        #expect(try entry(library, "Tetris").summary == "Advance")
    }

    func entry(_ pool: DatabasePool, _ title: String) throws -> LibraryEntry {
        try #require(try pool.read { try LibraryStore.entries($0) }.first { $0.title == title || $0.path.contains(title) })
    }

    @Test func localEditsOverrideCatalogAndSurviveRematch_resetRestoresCatalog() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Hades")
        let stub = StubService(); stub.searches["Hades"] = hades()
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        _ = try await sync.syncPending()
        let id = try entry(library, "Hades").id

        try LibraryStore.setEdits([.title: "Hades (Steam)", .year: "2019", .genres: "Roguelike, Action", .summary: "My note", .developer: "SG"],
                                  entryID: id, in: library)
        let edited = try entry(library, "Hades (Steam)")
        #expect(edited.year == 2019 && edited.genres == "Roguelike, Action" && edited.summary == "My note")
        #expect(edited.developer == "SG" && edited.edited && edited.matchState == "auto")

        _ = try await sync.rematch(entryID: id)                          // automatic match again
        #expect(try entry(library, "Hades (Steam)").summary == "My note")  // edit kept

        try LibraryStore.setEdits([.summary: nil], entryID: id, in: library)  // clearing one field restores catalog text
        #expect(try entry(library, "Hades (Steam)").summary == "Defy the god of the dead.\nHack and slash.")
        try LibraryStore.resetEdits(entryID: id, in: library)
        let back = try entry(library, "Hades")
        #expect(back.year == 2020 && !back.edited)
    }

    @Test func matchAgainTriesTheEditedTitleFirst_thenTheOriginal() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "hds_final")
        try addEntry(library, "Celeste")
        let stub = StubService()
        stub.searches["Hades"] = hades()
        stub.searches["Celeste"] = TGDBSearch(games: [.init(id: 5, gameTitle: "Celeste", platform: 1)], imageBase: "https://cdn.test/",
                                              boxart: [:], platforms: [:], remaining: 900)
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        let cryptic = try entry(library, "hds_final").id, plain = try entry(library, "Celeste").id
        try LibraryStore.setEdits([.title: "Hades"], entryID: cryptic, in: library)
        try LibraryStore.setEdits([.title: "My mountain game"], entryID: plain, in: library)
        #expect(try await sync.rematch(entryID: cryptic) == .matched("Hades"))
        #expect(try await sync.rematch(entryID: plain) == .matched("Celeste"))
    }

    @Test func manualChoiceCanPickAnyPlatform_andNeverGetsReplacedAutomatically() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Hades")
        let stub = StubService()
        let search = TGDBSearch(
            games: [.init(id: 4000, gameTitle: "Hades", releaseDate: "2020-09-17", platform: 4971, overview: "Switch version", genres: [1])],
            imageBase: "https://cdn.test/b/", boxart: [:], platforms: [4971: "Nintendo Switch"], remaining: 800)
        stub.searches["Hades"] = search
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        // Automatic matching refuses a console-only listing...
        #expect(try await sync.syncPending().noMatch == 1)
        // ...but a person can pick it.
        let id = try entry(library, "Hades").id
        let candidate = try #require(try await sync.candidates(for: "Hades").first)
        #expect(candidate.platform == "Nintendo Switch" && candidate.year == 2020)
        try LibraryStore.setEdits([.title: "Old edit"], entryID: id, in: library)
        try await sync.choose(candidate, for: id)

        let chosen = try entry(library, "Hades")
        #expect(chosen.matchState == "override" && chosen.summary == "Switch version")
        #expect(!chosen.edited)                                           // old game's edits cleared

        stub.searches["Hades"] = hades()                                  // a better automatic match now exists
        #expect(try await sync.rematch(entryID: id) == .keptManual)
        #expect(try entry(library, "Hades").summary == "Switch version")
    }

    @Test func editionSuffixesAndPunctuationDoNotHideTheBaseGame() {
        #expect(TitleMatcher.baseTitle("The Witcher 3: Wild Hunt — Remastered") == "The Witcher 3: Wild Hunt")
        #expect(TitleMatcher.baseTitle("Pathfinder: Wrath of the Righteous - Enhanced Edition") == "Pathfinder: Wrath of the Righteous")
        #expect(TitleMatcher.baseTitle("Pokémon Gold") == nil)                   // "Gold" alone is a title, not an edition
        #expect(TitleMatcher.normalize("S.T.A.L.K.E.R. 2") == TitleMatcher.normalize("STALKER 2"))
        #expect(TitleMatcher.normalize("Blade & Sorcery") == TitleMatcher.normalize("Blade and Sorcery"))
    }

    @Test func missWithAnEditionSuffixSearchesTheBaseTitleOnce() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Metro Exodus Enhanced Edition")
        let stub = StubService()
        stub.searches["Metro Exodus"] = TGDBSearch(
            games: [.init(id: 7, gameTitle: "Metro Exodus", platform: 1, overview: "Trains")],
            imageBase: "https://cdn.test/", boxart: [:], platforms: [1: "PC"], remaining: 800)
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        #expect(try await sync.syncPending().matched == 1)
        #expect(stub.searchCalls == ["Metro Exodus Enhanced Edition", "Metro Exodus"])
    }

    @Test func similarityRanksNearTitlesAndRejectsUnrelated() {
        #expect(TitleMatcher.similarity("Civilization VI", "Sid Meier's Civilization VI") >= 0.85)
        #expect(TitleMatcher.similarity("Stardew Valley v1.6", "Stardew Valley") >= 0.6)
        #expect(TitleMatcher.similarity("Hades", "Hades II") >= 0.6)
        #expect(TitleMatcher.similarity("Portal 2", "Celeste") < 0.3)
    }

    @Test func missKeepsCloseListingsAsSuggestions_pickingOneMatchesAndClearsThem() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Civilization VI")
        let stub = StubService()
        stub.searches["Civilization VI"] = TGDBSearch(
            games: [
                .init(id: 1, gameTitle: "Sid Meier's Civilization VI", releaseDate: "2016-10-21", platform: 37, overview: "4X"),
                .init(id: 2, gameTitle: "Civilization VI: Rise and Fall", platform: 1),
                .init(id: 3, gameTitle: "Civil War General", platform: 1),
            ],
            imageBase: "https://cdn.test/b/",
            boxart: [1: [.init(id: 9, type: "boxart", side: "front", filename: "boxart/front/1.jpg")]],
            platforms: [37: "Mac OS", 1: "PC"], remaining: 900)
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        #expect(try await sync.syncPending().noMatch == 1)               // never auto-applied
        let id = try entry(library, "Civilization VI").id
        let suggestions = try MetadataSync.suggestions(for: id, in: library)
        #expect(suggestions.map(\.id) == ["tgdb:1", "tgdb:2"])                     // unrelated title left out
        #expect(suggestions[0].platform == "Mac OS" && suggestions[0].coverURL?.lastPathComponent == "1.jpg")

        try await sync.choose(suggestions[0], for: id)
        #expect(try entry(library, "Sid Meier's Civilization VI").summary == "4X")
        #expect(try MetadataSync.suggestions(for: id, in: library).isEmpty)
        #expect(stub.searchCalls == ["Civilization VI"])                // picking needed no second search
    }

    @Test func favouriteToggles_removeDropsEverythingButNotTheCatalog() async throws {
        let (catalog, library, art) = try setUp()
        try addEntry(library, "Hades"); try addEntry(library, "Celeste")
        let stub = StubService(); stub.searches["Hades"] = hades()
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        _ = try await sync.syncPending()
        let id = try entry(library, "Hades").id

        try LibraryStore.setFavourite(true, entryID: id, in: library)
        #expect(try entry(library, "Hades").favourite)
        try LibraryStore.setFavourite(false, entryID: id, in: library)
        #expect(!(try entry(library, "Hades").favourite))

        try LibraryStore.setEdits([.title: "x"], entryID: id, in: library)
        try LibraryStore.remove(entryID: id, in: library)
        let titles = try await library.read { try LibraryStore.entries($0).map(\.title) }
        #expect(titles == ["Celeste"])
        let leftovers = try await library.read { db in
            try Int.fetchOne(db, sql: """
                SELECT (SELECT COUNT(*) FROM match) + (SELECT COUNT(*) FROM override)
                     + (SELECT COUNT(*) FROM lookup WHERE entry_id = ?)
                     + (SELECT COUNT(*) FROM entry_file WHERE entry_id = ?)
                """, arguments: [id, id])
        }
        #expect(leftovers == 0)
        #expect(try await catalog.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM game") } == 1)   // cache kept
    }
}
