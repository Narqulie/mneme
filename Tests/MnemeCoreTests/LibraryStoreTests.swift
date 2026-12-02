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
        #expect(found.first?.kind == "app")
    }

    @Test func droppedExecutableIsAccepted_plainFileIsNot() throws {
        let games = try makeTree().appendingPathComponent("Games")
        #expect(GameScanner.candidates(in: games.appendingPathComponent("run-me")).first?.kind == "executable")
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
        let streams = [StreamGame(hostID: "A", hostName: "PC", appID: "1", name: "Hades", boxart: nil),
                       StreamGame(hostID: "A", hostName: "PC", appID: "2", name: "Celeste", boxart: nil)]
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
        _ = try LibraryStore.importStreams([StreamGame(hostID: "A", hostName: "PC", appID: "1", name: "Hades", boxart: nil)], into: pool)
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
