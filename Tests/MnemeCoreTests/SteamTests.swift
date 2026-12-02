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
                                         header: URL(string: "https://cdn.test/header.jpg"))
        steam.missing = ["library_600x900.jpg"]   // a newer listing without the classic cover path
        let tgdb = StubService()
        let sync = MetadataSync(service: tgdb, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        #expect(try await sync.syncPending().matched == 1)
        #expect(tgdb.searchCalls.isEmpty)                                    // no TheGamesDB allowance spent
        let entry = try #require(try entries(library).first)
        #expect(entry.summary == "Dig." && entry.genres == "Strategy" && entry.developer == "Hungry Couch")
        #expect(entry.coverSHA == nil && entry.heroSHA != nil)              // hero from library_hero.jpg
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

    @Test func withoutATheGamesDBKeyOnlySteamIsAsked_andMissesAreTriedAgain() async throws {
        let (catalog, library, art) = try base.setUp()
        try base.addEntry(library, "Moldwasher")
        try base.addEntry(library, "Desktop")
        let steam = StubSteam()
        steam.hits["Moldwasher"] = [SteamHit(id: 3688130, name: "Moldwasher")]
        steam.hits["Desktop"] = [SteamHit(id: 1, name: "Little Writer Desktop Companion")]   // not exact: no match
        steam.games[3688130] = SteamGame(id: 3688130, name: "Moldwasher")
        let sync = MetadataSync(service: nil, steam: steam, catalog: catalog, library: library, artDirectory: art, pause: .zero)

        #expect(try await sync.syncPending().matched == 1)
        _ = try await sync.syncPending()
        #expect(steam.searchCalls.filter { $0 == "Desktop" }.count == 2)   // unrecorded miss, asked again
        #expect(steam.searchCalls.filter { $0 == "Moldwasher" }.count == 1)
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
