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
