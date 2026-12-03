import Foundation
import GRDB
import Testing
@testable import MnemeCore

@Suite struct LibraryStoreTests {
    /// Builds a temp tree: Games/Hades.app, Games/Nested/Celeste.app, Games/run-me (executable),
    /// Games/readme.txt (not executable).
    func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-\(UUID().uuidString)")
        let games = root.appendingPathComponent("Games")
        for path in ["Hades.app/Contents", "Nested/Celeste.app/Contents"] {
            try FileManager.default.createDirectory(
                at: games.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let plist: [String: Any] = ["CFBundleName": "Hades II", "CFBundleIdentifier": "x.hades"]
        try (plist as NSDictionary).write(to: games.appendingPathComponent("Hades.app/Contents/Info.plist"))
        let script = games.appendingPathComponent("run-me")
        try "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try "notes".write(to: games.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        return root
    }

    func library() throws -> DatabasePool {
        // A directory name with a space, like ~/Library/Application Support, exercises the ATTACH URI.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme db-\(UUID().uuidString)")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        return try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"),
                                        catalogURL: dir.appendingPathComponent("catalog.db"))
    }

    @Test func droppedAppUsesBundleName() throws {
        let tree = try makeTree()
        let found = GameScanner.candidates(in: tree.appendingPathComponent("Games/Hades.app"))
        #expect(found.map(\.title) == ["Hades II"])
        #expect(found.first?.kind == .app)
    }

    @Test func droppedExecutableIsAccepted_plainFileIsNot() throws {
        let games = try makeTree().appendingPathComponent("Games")
        #expect(GameScanner.candidates(in: games.appendingPathComponent("run-me")).first?.kind == .executable)
        #expect(GameScanner.candidates(in: games.appendingPathComponent("readme.txt")).isEmpty)
    }

    @Test func folderDropFindsNestedAppsOnly() throws {
        let games = try makeTree().appendingPathComponent("Games")
        let titles = GameScanner.candidates(in: games).map(\.title).sorted()
        #expect(titles == ["Celeste", "Hades II"])   // no run-me, no readme
    }

    @Test func addingTwiceSkipsDuplicates() throws {
        let games = try makeTree().appendingPathComponent("Games")
        let pool = try library()
        let first = try LibraryStore.add(urls: [games], to: pool)
        let second = try LibraryStore.add(urls: [games, games.appendingPathComponent("readme.txt")], to: pool)
        #expect(first == AddResult(added: 2, skipped: 0, ignored: 0))
        #expect(second == AddResult(added: 0, skipped: 2, ignored: 1))
        let titles = try pool.read { try LibraryStore.entries($0).map(\.title) }
        #expect(titles == ["Celeste", "Hades II"])
    }
}

@Suite struct CollectionTests {
    @Test func collectionsHoldGames_andDeletingEitherSideLeavesTheOther() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-coll-\(UUID().uuidString)")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
        let streams = [StreamGame(hostID: "A", hostName: "PC", name: "Hades", boxart: nil),
                       StreamGame(hostID: "A", hostName: "PC", name: "Celeste", boxart: nil)]
        _ = try LibraryStore.importStreams(streams, into: pool)
        let ids = try pool.read { try LibraryStore.entries($0) }.map(\.id)

        let coop = try LibraryStore.createCollection("Co-op", adding: ids[0], in: pool)
        try LibraryStore.setMember(true, entryID: ids[1], collectionID: coop, in: pool)
        try LibraryStore.renameCollection(coop, to: "Co-op with Astrid", in: pool)
        var shelves = try pool.read { try LibraryStore.collections($0) }
        #expect(shelves.map(\.name) == ["Co-op with Astrid"] && shelves[0].entries == Set(ids))

        try LibraryStore.remove(entryID: ids[0], in: pool)              // the game goes, the shelf stays
        shelves = try pool.read { try LibraryStore.collections($0) }
        #expect(shelves[0].entries == [ids[1]])
        try LibraryStore.deleteCollection(coop, in: pool)               // the shelf goes, the game stays
        #expect(try pool.read { try LibraryStore.collections($0) }.isEmpty)
        #expect(try pool.read { try LibraryStore.entries($0) }.count == 1)
    }
}

@Suite struct PlayTimeTests {
    @Test func finishedSessionsAddUp_openOnesDoNot_andTheWeekIsTheLastSevenDays() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-play-\(UUID().uuidString)")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
        _ = try LibraryStore.importStreams([StreamGame(hostID: "A", hostName: "PC", name: "Hades", boxart: nil)], into: pool)
        let id = try #require(try pool.read { try LibraryStore.entries($0) }.first).id
        let now = Date()
        let old = try LibraryStore.recordLaunch(entryID: id, at: now.addingTimeInterval(-30 * 86_400), in: pool)
        try LibraryStore.endSessions([old], at: now.addingTimeInterval(-30 * 86_400 + 3_600), in: pool)
        let recent = try LibraryStore.recordLaunch(entryID: id, at: now.addingTimeInterval(-1_800), in: pool)
        try LibraryStore.endSessions([recent], at: now, in: pool)
        try LibraryStore.endSessions([recent], at: now.addingTimeInterval(999), in: pool)   // ending twice changes nothing
        _ = try LibraryStore.recordLaunch(entryID: id, in: pool)                              // still running

        let entry = try #require(try pool.read { try LibraryStore.entries($0) }.first)
        #expect(entry.playSeconds == 3_600 + 1_800 && entry.weekSeconds == 1_800)
    }
}

@Suite struct MovedAndWatchedTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-move-\(UUID().uuidString)")

    func pool() throws -> DatabasePool {
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        return try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
    }

    func makeApp(_ path: String) throws -> URL {
        let app = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        return app
    }

    @Test func aMovedAppKeepsItsEntry() throws {
        let pool = try pool()
        let app = try makeApp("Games/Hades.app")
        _ = try LibraryStore.add(urls: [app], to: pool)
        let id = try #require(try pool.read { try LibraryStore.entries($0) }.first).id
        try LibraryStore.setFavourite(true, entryID: id, in: pool)

        let moved = dir.appendingPathComponent("Elsewhere/Hades Renamed.app")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: app, to: moved)
        #expect(try LibraryStore.relocateMoved(in: pool) == 1)
        let entry = try #require(try pool.read { try LibraryStore.entries($0) }.first)
        #expect(entry.id == id && entry.favourite && entry.path == moved.standardizedFileURL.path)
        #expect(try LibraryStore.relocateMoved(in: pool) == 0)
    }

    @Test func watchedFoldersAddNewGames_butNotOnesRemovedByHand() throws {
        let pool = try pool()
        let games = dir.appendingPathComponent("Games")
        _ = try makeApp("Games/Celeste.app")
        try LibraryStore.setWatched(true, folder: games, in: pool)
        #expect(try LibraryStore.rescanWatched(in: pool).added == 1)
        _ = try makeApp("Games/Hades.app")
        #expect(try LibraryStore.rescanWatched(in: pool).added == 1)

        let hades = try #require(try pool.read { try LibraryStore.entries($0) }.first { $0.title == "Hades" })
        try LibraryStore.remove(entryID: hades.id, in: pool)
        #expect(try LibraryStore.rescanWatched(in: pool).added == 0)
        #expect(try LibraryStore.add(urls: [games.appendingPathComponent("Hades.app")], to: pool).added == 1)   // by hand
        try LibraryStore.setWatched(false, folder: games, in: pool)
        #expect(try pool.read { try LibraryStore.watchedFolders($0) }.isEmpty)
    }
}

@Suite struct StatusTests {
    @Test func statusIsStamped_andPlayingMarksOnlyNewOrWishlistGames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-status-\(UUID().uuidString)")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
        let games = ["A", "B", "C"].enumerated().map { StreamGame(hostID: "H", hostName: "PC", name: $0.element, boxart: nil) }
        _ = try LibraryStore.importStreams(games, into: pool)
        let ids = Dictionary(uniqueKeysWithValues: try pool.read { try LibraryStore.entries($0) }.map { ($0.title, $0.id) })

        try LibraryStore.setStatus(.finished, entryID: ids["A"]!, at: Date(timeIntervalSince1970: 1_000), in: pool)
        try LibraryStore.setStatus(.wishlist, entryID: ids["B"]!, in: pool)
        for id in ids.values { try LibraryStore.markPlayingIfNew(entryID: id, in: pool) }
        let byTitle = Dictionary(uniqueKeysWithValues: try pool.read { try LibraryStore.entries($0) }.map { ($0.title, $0) })
        #expect(byTitle["A"]?.status == .finished && byTitle["A"]?.statusAt == 1_000)   // a finished game stays finished
        #expect(byTitle["B"]?.status == .playing && byTitle["C"]?.status == .playing)
        try LibraryStore.setStatus(nil, entryID: ids["C"]!, in: pool)
        #expect(try pool.read { try LibraryStore.entries($0) }.first { $0.title == "C" }?.statusAt == nil)
    }
}

@Suite struct CustomArtTests {
    @Test func customArtWinsOverCatalogArt_untilCleared() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-art-\(UUID().uuidString)")
        let catalogURL = dir.appendingPathComponent("catalog.db")
        let catalog = try CatalogDatabase.openWriter(at: catalogURL)
        let pool = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: catalogURL)
        _ = try LibraryStore.importStreams([StreamGame(hostID: "H", hostName: "PC", name: "Hades", boxart: nil)], into: pool)
        let id = try #require(try pool.read { try LibraryStore.entries($0) }.first).id
        try catalog.write { db in
            try db.execute(sql: "INSERT INTO game(id, name) VALUES (7, 'Hades')")
            try db.execute(sql: "INSERT INTO art(game_id, kind, url, sha256) VALUES (7, 'cover', 'x', 'catalogsha')")
        }
        try pool.write { try $0.execute(sql: "INSERT INTO match(entry_id, catalog_game_id, confidence, state, method) VALUES (?, 7, 1, 'auto', 'title')", arguments: [id]) }
        #expect(try pool.read { try LibraryStore.entries($0) }.first?.coverSHA == "catalogsha")

        let art = dir.appendingPathComponent("art")
        try LibraryStore.setCustomArt(Data("mine".utf8), ext: "PNG", kind: .cover, entryID: id, artDirectory: art, in: pool)
        let entry = try #require(try pool.read { try LibraryStore.entries($0) }.first)
        #expect(entry.coverSHA != "catalogsha" && entry.customArt)
        #expect(FileManager.default.fileExists(atPath: art.appendingPathComponent("\(entry.coverSHA!).png").path))
        try LibraryStore.clearCustomArt(entryID: id, in: pool)
        #expect(try pool.read { try LibraryStore.entries($0) }.first?.coverSHA == "catalogsha")
    }
}

@Suite struct SmallStoreTests {
    func pool() throws -> DatabasePool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-small-\(UUID().uuidString)")
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        return try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: dir.appendingPathComponent("catalog.db"))
    }

    @Test func removeMatchKeepsTheGameOutOfMatching_andEmulatorPicksRoundTrip() async throws {
        let pool = try pool()
        _ = try LibraryStore.importStreams([StreamGame(hostID: "H", hostName: "PC", name: "Hades", boxart: nil)], into: pool)
        let id = try #require(try await pool.read { try LibraryStore.entries($0) }.first).id
        try await pool.write { try $0.execute(sql: "INSERT INTO match(entry_id, catalog_game_id, confidence, state, method) VALUES (?, 1, 1, 'auto', 'title')", arguments: [id]) }
        try LibraryStore.removeMatch(entryID: id, in: pool)
        let unmatched = try await pool.read { try LibraryStore.entries($0) }.first?.isMatched == false
        #expect(unmatched)
        let steam = StubSteam()
        steam.hits["Hades"] = [SteamHit(id: 1, name: "Hades")]
        steam.games[1] = SteamGame(id: 1, name: "Hades")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-small-art-\(UUID().uuidString)")
        let catalog = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("c.db"))
        let sync = MetadataSync(service: nil, steam: steam, catalog: catalog, library: pool, artDirectory: dir, pause: .zero)
        #expect(try await sync.syncPending().matched == 0)   // left alone until Match Games Again

        try LibraryStore.setEmulator(.retroArch("snes9x"), for: "snes", in: pool)
        try LibraryStore.setEmulator(.openEmu, for: "gba", in: pool)
        let picks = try await pool.read { try LibraryStore.emulatorChoices($0) }
        #expect(picks == ["snes": .retroArch("snes9x"), "gba": .openEmu])
    }

    @Test func plainLaunchPlans() throws {
        let none = Installed(applications: [], retroArchCores: FileManager.default.temporaryDirectory)
        #expect(try LaunchPlan.make(kind: .app, path: "/System/Applications/Chess.app", platform: nil, chosen: nil, installed: none)
                == .open(URL(fileURLWithPath: "/System/Applications/Chess.app")))
        #expect(throws: LaunchPlan.Failure.missingFile("/nowhere/Gone.app")) {
            try LaunchPlan.make(kind: .app, path: "/nowhere/Gone.app", platform: nil, chosen: nil, installed: none)
        }
        #expect(throws: LaunchPlan.Failure.missingFile("heroic://launch/gog/1")) {
            try LaunchPlan.make(kind: .steam, path: "heroic://launch/gog/1", platform: nil, chosen: nil, installed: none)
        }
    }

    @Test func keyValuesKeepEscapesAndNesting() {
        let parsed = SteamLibrary.parse(#"""
            "libraryfolders" { "0" { "path" "C:\\Games\\Steam" "label" "" "apps" { "620" "1" } } }
            """#)
        let folder = parsed["libraryfolders"]?.dictionary?["0"]?.dictionary
        #expect(folder?["path"]?.string == #"C:\Games\Steam"# && folder?["label"]?.string == "")
        #expect(folder?["apps"]?.dictionary?["620"]?.string == "1")
    }
}
