import Foundation
import GRDB
import Testing
@testable import MnemeCore

final class StubSteam: SteamService, @unchecked Sendable {
    var hits: [String: [SteamHit]] = [:]
    var games: [Int: SteamGame] = [:]
    var missing: Set<String> = []          // art files that answer 404
    private(set) var searchCalls: [String] = []

    func search(_ term: String) async throws -> [SteamHit] { searchCalls.append(term); return hits[term] ?? [] }
    func details(appID: Int) async throws -> SteamGame? { games[appID] }
    func download(_ url: URL) async throws -> Data {
        if missing.contains(url.lastPathComponent) { throw SteamError.http(404) }
        return Data("steam:\(url.lastPathComponent)".utf8)
    }
}

@Suite struct SteamTests {
    let base = MetadataSyncTests()

    func entries(_ pool: DatabasePool) throws -> [LibraryEntry] { try pool.read { try LibraryStore.entries($0) } }

    @Test func steamComesFirstForMacGames_andFillsTheEntry() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Drill Core")
        let steam = StubSteam()
        steam.hits["Drill Core"] = [SteamHit(id: 9, name: "Drill Core Soundtrack"), SteamHit(id: 2821800, name: "Drill Core")]
        steam.games[2821800] = SteamGame(id: 2821800, name: "Drill Core", summary: "Dig.", released: 1_700_000_000,
                                         genres: ["Strategy"], developers: ["Hungry Couch"],
                                         header: URL(string: "https://cdn.test/header.jpg"),
                                         capsule: URL(string: "https://cdn.test/hash/library_capsule.jpg"))
        steam.missing = ["library_600x900.jpg"]   // a newer listing without the classic cover path
        let tgdb = StubService()
        let sync = MetadataSync(service: tgdb, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        #expect(try await sync.syncPending().matched == 1)
        #expect(tgdb.searchCalls.isEmpty)                                    // no TheGamesDB allowance spent
        let entry = try #require(try entries(library).first)
        #expect(entry.summary == "Dig." && entry.genres == "Strategy" && entry.developer == "Hungry Couch")
        #expect(entry.coverSHA != nil && entry.heroSHA != nil)              // cover from the capsule, hero from library_hero.jpg
    }

    @Test func coverlessSteamGamesGetTheCapsuleOnTheNextSync() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Moldwasher")
        let steam = StubSteam()
        steam.hits["Moldwasher"] = [SteamHit(id: 3688130, name: "Moldwasher")]
        steam.games[3688130] = SteamGame(id: 3688130, name: "Moldwasher")
        steam.missing = ["library_600x900.jpg"]
        let first = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        #expect(try await first.syncPending().matched == 1)
        #expect(try entries(library).first?.coverSHA == nil)

        steam.games[3688130] = SteamGame(id: 3688130, name: "Moldwasher",
                                         capsule: URL(string: "https://cdn.test/hash/library_capsule.jpg"))
        let second = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        _ = try await second.syncPending()
        #expect(try entries(library).first?.coverSHA != nil)
    }

    @Test func steamMissFallsBackToTheGamesDB_andROMsNeverAskSteam() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Hades")
        _ = try LibraryStore.add(urls: [try touch(art.deletingLastPathComponent(), "Roms/SNES/Tetris.sfc")], to: library)
        let steam = StubSteam()
        let tgdb = StubService()
        tgdb.searches["Hades"] = base.hades()
        let sync = MetadataSync(service: tgdb, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        _ = try await sync.syncPending()
        #expect(steam.searchCalls == ["Hades"])
        #expect(tgdb.searchCalls.contains("Hades") && tgdb.searchCalls.contains("Tetris"))
        #expect(try entries(library).first { $0.title == "Hades" }?.isMatched == true)
    }

    @Test func withoutAKeyOnlySteamIsAsked_ROMsWait_andMissesWaitForAKey() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Moldwasher")
        try base.addEntry(library, "Desktop")
        _ = try LibraryStore.add(urls: [try touch(art.deletingLastPathComponent(), "Roms/SNES/Tetris.sfc")], to: library)
        let steam = StubSteam()
        steam.hits["Moldwasher"] = [SteamHit(id: 3688130, name: "Moldwasher")]
        steam.hits["Desktop"] = [SteamHit(id: 1, name: "Little Writer Desktop Companion")]   // not exact: no match
        steam.games[3688130] = SteamGame(id: 3688130, name: "Moldwasher")
        let noKey = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        let first = try await noKey.syncPending()
        #expect(first.matched == 1 && first.noMatch == 1 && first.waitingForKey == 1)
        #expect(try await noKey.syncPending().matched == 0)
        #expect(steam.searchCalls == ["Desktop", "Moldwasher"] || steam.searchCalls == ["Moldwasher", "Desktop"])

        // A key arrives: the Steam-only miss and the ROM are asked about on TheGamesDB.
        let tgdb = StubService()
        let withKey = MetadataSync(service: tgdb, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        try await withKey.forgetSteamOnlyMisses()
        _ = try await withKey.syncPending()
        #expect(Set(tgdb.searchCalls) == ["Desktop", "Tetris"])
        #expect(tgdb.platformFilters.contains { $0 == [6] })   // the ROM search is limited to SNES listings
    }

    @Test func steamTakesTheFullTitleBeforeTheBaseTitle_andSkipsWhatIsNotTheGame() async throws {
        let steam = StubSteam()
        steam.hits["Metro Exodus Enhanced Edition"] = [SteamHit(id: 1, name: "Metro Exodus"), SteamHit(id: 2, name: "Metro Exodus Enhanced Edition")]
        steam.games[1] = SteamGame(id: 1, name: "Metro Exodus")
        steam.games[2] = SteamGame(id: 2, name: "Metro Exodus Enhanced Edition")
        #expect(try await steam.exactMatch(for: "Metro Exodus Enhanced Edition", in: steam.search("Metro Exodus Enhanced Edition"))?.id == 2)

        // The details name must match too: an id that turns out to be something else is passed over.
        steam.hits["Hades"] = [SteamHit(id: 3, name: "Hades"), SteamHit(id: 4, name: "Hades")]
        steam.games[3] = SteamGame(id: 3, name: "Hades - Original Soundtrack")
        steam.games[4] = SteamGame(id: 4, name: "Hades")
        #expect(try await steam.exactMatch(for: "Hades", in: steam.search("Hades"))?.id == 4)
    }

    @Test func titlesInOtherScriptsMatchOnlyThemselves() async throws {
        let steam = StubSteam()
        steam.games[1] = SteamGame(id: 1, name: "三国志")
        #expect(try await steam.exactMatch(for: "原神", in: [SteamHit(id: 1, name: "三国志")]) == nil)
        #expect(try await steam.exactMatch(for: "三国志", in: [SteamHit(id: 1, name: "三国志")])?.id == 1)
        steam.games[2] = SteamGame(id: 2, name: "!!!")
        #expect(try await steam.exactMatch(for: "???", in: [SteamHit(id: 2, name: "!!!")]) == nil)   // nothing left to compare
        #expect(TitleMatcher.normalize("Ведьмак 3") == "ведьмак 3")
    }

    @Test func aDelistedGameDoesNotStopCoverRepair_andRepairCanBeTurnedOff() async throws {
        let (catalog, library, art) = try base.setUp()
        for (id, title) in [(1, "Gone"), (2, "Fine")] {
            try base.addEntry(library, title)
            try await catalog.write { try $0.execute(sql: "INSERT INTO game(id, name, steam_id) VALUES (?, ?, ?)", arguments: [id, title, id]) }
            try await library.write { try $0.execute(sql: "INSERT INTO match(entry_id, catalog_game_id, confidence, method, state) VALUES (?, ?, 1, 'title', 'auto')", arguments: [id, id]) }
        }
        let steam = StubSteam()   // 1 is no longer in the store
        steam.games[2] = SteamGame(id: 2, name: "Fine")
        let sync = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        _ = try await sync.syncPending(repairCovers: false)
        #expect(try entries(library).allSatisfy { $0.coverSHA == nil })
        _ = try await sync.syncPending()
        #expect(try entries(library).first { $0.title == "Fine" }?.coverSHA != nil)
    }

    @Test func oneSourceRefusingDoesNotStopTheOther_andOfflineEndsQuietly() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Drill Core")
        _ = try LibraryStore.add(urls: [try touch(art.deletingLastPathComponent(), "Roms/SNES/Tetris.sfc")], to: library)
        let steam = StubSteam()
        steam.hits["Drill Core"] = [SteamHit(id: 9, name: "Drill Core")]
        steam.games[9] = SteamGame(id: 9, name: "Drill Core")
        let tgdb = StubService()
        tgdb.failure = TGDBError.quotaExhausted
        let sync = MetadataSync(service: tgdb, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        let report = try await sync.syncPending()
        #expect(report.matched == 1 && report.stoppedEarly != nil)        // Steam went on; Tetris stays pending

        tgdb.failure = URLError(.notConnectedToInternet)
        let offline = try await sync.syncPending()
        #expect(offline.stoppedEarly == "Offline. Matching goes on next time." && offline.failed == 0)
    }

    @Test func closeSteamTitlesBecomePossibleMatches_andPickingOneUsesSteam() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Blade Sorcery")
        let steam = StubSteam()
        steam.hits["Blade Sorcery"] = [SteamHit(id: 629730, name: "Blade & Sorcery"), SteamHit(id: 5, name: "Farming Simulator")]
        steam.games[629730] = SteamGame(id: 629730, name: "Blade & Sorcery", summary: "VR melee.")
        let sync = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        #expect(try await sync.syncPending().noMatch == 1)

        let id = try #require(try entries(library).first).id
        let possible = try MetadataSync.suggestions(for: id, in: library)
        #expect(possible.map(\.id) == ["steam:629730"] && possible[0].platform == "Steam")
        try await sync.choose(possible[0], for: id)
        let entry = try #require(try entries(library).first)
        #expect(entry.summary == "VR melee." && entry.matchState == "override")
        #expect(try MetadataSync.suggestions(for: id, in: library).isEmpty)
    }

    @Test func steamDatesAndDescriptionsAreReadable() {
        #expect(SteamClient.parseDate("Jun 23, 2026") == 1_782_172_800)
        #expect(SteamClient.parseDate("23 Jun, 2026") == 1_782_172_800)
        #expect(SteamClient.parseDate("Coming soon") == nil)
        #expect(SteamClient.plainText("Clean &quot;moldy&quot; messes<br>&amp; more ") == "Clean \"moldy\" messes& more")
    }

    private func touch(_ dir: URL, _ path: String) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url
    }
}

@Suite struct SteamLibraryTests {
    @Test func installedGamesComeFromEveryLibraryFolder_andHandAddedAppsAreNotDoubled() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-steamlib-\(UUID().uuidString)")
        let second = root.appendingPathComponent("External Drive/SteamLibrary")
        func write(_ url: URL, _ text: String) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write(root.appendingPathComponent("steamapps/libraryfolders.vdf"), """
            "libraryfolders"
            {
            \t"0" { "path" "\(root.path)" "apps" { "620" "123" } }
            \t"1"
            \t{
            \t\t"path"\t\t"\(second.path)"
            \t}
            }
            """)
        func manifest(_ id: Int, _ name: String, _ dir: String, flags: Int = 4) -> String {
            "\"AppState\"\n{\n\t\"appid\"\t\t\"\(id)\"\n\t\"name\"\t\t\"\(name)\"\n\t\"StateFlags\"\t\t\"\(flags)\"\n\t\"installdir\"\t\t\"\(dir)\"\n\t\"UserConfig\" { \"language\" \"english\" }\n}\n"
        }
        try write(root.appendingPathComponent("steamapps/appmanifest_620.acf"), manifest(620, "Portal 2", "Portal 2"))
        try write(root.appendingPathComponent("steamapps/appmanifest_228980.acf"), manifest(228980, "Steamworks Common Redistributables", "Steamworks Shared"))
        try write(root.appendingPathComponent("steamapps/appmanifest_9.acf"), manifest(9, "Downloading", "D", flags: 1026))
        try write(second.appendingPathComponent("steamapps/appmanifest_1145360.acf"), manifest(1145360, "Hades", "Hades"))

        let games = SteamLibrary.installed(root: root)
        #expect(games.map(\.name) == ["Hades", "Portal 2"])
        #expect(games[0].path == "steam://rungameid/1145360" && SteamLibrary.appID(games[0].path) == 1145360)
        #expect(games[0].folder.path.hasSuffix("SteamLibrary/steamapps/common/Hades"))

        let dir = root.appendingPathComponent("db")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
        let portalApp = root.appendingPathComponent("steamapps/common/Portal 2/Portal 2.app")
        try FileManager.default.createDirectory(at: portalApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        _ = try LibraryStore.add(urls: [portalApp], to: pool)            // added by hand earlier
        #expect(try LibraryStore.importSteam(games, into: pool).added == 1)
        #expect(try LibraryStore.importSteam(games, into: pool).added == 0)
        let hades = try #require(try pool.read { try LibraryStore.entries($0) }.first { $0.kind == .steam })
        #expect(try LaunchPlan.make(kind: .steam, path: hades.path, platform: nil, chosen: nil,
                                    installed: Installed(applications: [], retroArchCores: root)) == .open(URL(string: hades.path)!))
        try LibraryStore.remove(entryID: hades.id, in: pool)
        #expect(try LibraryStore.importSteam(games, into: pool).added == 0)   // removed stays removed
    }

    @Test func aSteamGameIsMatchedByItsAppIDNotItsTitle() async throws {
        let base = MetadataSyncTests()
        let (catalog, library, art) = try base.setUp()
        let game = InstalledSteamGame(appID: 1145360, name: "HADES (beta branch)", folder: art)
        _ = try LibraryStore.importSteam([game], into: library)
        let steam = StubSteam()
        steam.games[1145360] = SteamGame(id: 1145360, name: "Hades")
        let sync = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)
        #expect(try await sync.syncPending().matched == 1)
        #expect(steam.searchCalls.isEmpty)
    }
}


@Suite struct LinkTests {
    func entry(_ id: Int64, _ title: String) -> LibraryEntry {
        LibraryEntry(id: id, title: title, path: "/\(title)", kind: .app, summary: nil, year: nil, genres: nil,
                     developer: nil, coverSHA: nil, heroSHA: nil, matchState: nil, edited: false, favourite: false,
                     lastPlayed: nil, platform: nil, localCover: nil)
    }

    @Test func aLinkPicksOneGameOrNone() {
        let games = [entry(1, "Doom 3"), entry(2, "Doom Eternal"), entry(3, "2048"), entry(4, "S.T.A.L.K.E.R. 2"), entry(2048, "Hades")]
        #expect(LibraryStore.pick("", in: games) == nil)
        #expect(LibraryStore.pick("Doom", in: games) == nil)                // two games start with it
        #expect(LibraryStore.pick("doom eter", in: games)?.id == 2)         // only one does
        #expect(LibraryStore.pick("2048", in: games)?.id == 3)              // a title before an id
        #expect(LibraryStore.pick("stalker 2", in: games)?.id == 4)
        #expect(LibraryStore.pick("4", in: games)?.id == 4)
        #expect(LibraryStore.pick("ゼルダ", in: games) == nil)
    }
}

@Suite struct HeroicTests {
    @Test func gogAndEpicGamesComeFromHeroicsLists_withoutDLC() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-heroic-\(UUID().uuidString)")
        func write(_ path: String, _ object: Any) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }
        try write("gog_store/installed.json", ["installed": [
            ["appName": "1207658930", "install_path": "/Users/x/Games/Heroic/The Witcher", "platform": "osx", "is_dlc": false],
            ["appName": "999", "install_path": "/Users/x/Games/Heroic/DLC", "is_dlc": true],
            ["appName": "42", "install_path": "/Users/x/Games/Heroic/Unknown Title", "is_dlc": false]]])
        try write("store_cache/gog_library.json", ["games": [["app_name": "1207658930", "title": "The Witcher: Enhanced Edition", "runner": "gog"]]])
        try write("legendaryConfig/legendary/installed.json", [
            "Quail": ["app_name": "Quail", "title": "Hades", "install_path": "/Users/x/Games/Heroic/Hades", "is_dlc": false, "platform": "Mac"]])

        let games = HeroicLibrary.installed(root: root)
        #expect(games.map(\.title) == ["Hades", "The Witcher: Enhanced Edition", "Unknown Title"])
        #expect(games[0].path == "heroic://launch/legendary/Quail" && games[1].path == "heroic://launch/gog/1207658930")
        #expect(try LaunchPlan.make(kind: .heroic, path: games[0].path, platform: nil, chosen: nil,
                                    installed: Installed(applications: [], retroArchCores: root)) == .open(URL(string: games[0].path)!))

        let dir = root.appendingPathComponent("db")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
        #expect(try LibraryStore.importHeroic(games, into: pool).added == 3)
        #expect(try LibraryStore.importHeroic(games, into: pool).added == 0)
        #expect(HeroicLibrary.installed(root: root.appendingPathComponent("nothing")).isEmpty)

        // A native GOG Mac game: Heroic records the .app itself. Added by hand before, it is not added twice.
        try write("gog_store/installed.json", ["installed": [["appName": "7", "install_path": root.appendingPathComponent("Celeste.app").path, "is_dlc": false]]])
        let mac = HeroicLibrary.installed(root: root).filter { $0.appName == "7" }
        #expect(mac.first?.title == "Celeste")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Celeste.app/Contents"), withIntermediateDirectories: true)
        _ = try LibraryStore.add(urls: [root.appendingPathComponent("Celeste.app")], to: pool)
        #expect(try LibraryStore.importHeroic(mac, into: pool).added == 0)
    }
}
