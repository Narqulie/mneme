import Foundation
import GRDB
import Testing
@testable import MnemeCore

@Suite struct DatabaseTests {
    func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func streamPathsFromBeforeV6Merge_evenWhenARenameLeftTwoCopies() throws {
        let dir = tempDir()
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let queue = try DatabaseQueue(path: dir.appendingPathComponent("library.db").path)
        try LibraryDatabase.migrator.migrate(queue, upTo: "v5-tidy")
        try queue.write { db in
            // 0.1.0: the host was renamed, so Teardown came in twice; one copy is a favourite with a launch.
            try db.execute(sql: """
                INSERT INTO entry(id, title, added_at, favourite) VALUES (1, 'Teardown', 0, 1), (2, 'Teardown', 0, 0);
                INSERT INTO entry_file(entry_id, path, kind) VALUES
                    (1, 'moonlight://ABCD/Teardown?host=GamingPC', 'stream'), (2, 'moonlight://ABCD/Teardown?host=Den', 'stream');
                INSERT INTO session(entry_id, started_at) VALUES (1, 5), (2, 6);
                INSERT INTO dismissed(path) VALUES ('moonlight://ABCD/Desktop?host=GamingPC'), ('moonlight://ABCD/Desktop?host=Den');
                """)
        }
        try LibraryDatabase.migrator.migrate(queue)
        let (paths, entries, sessions, dismissed) = try queue.read { db in
            (try String.fetchAll(db, sql: "SELECT path FROM entry_file"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM entry"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session"),
             try String.fetchAll(db, sql: "SELECT path FROM dismissed"))
        }
        #expect(paths == ["moonlight://ABCD/Teardown"] && entries == 1 && sessions == 1)
        #expect(dismissed == ["moonlight://ABCD/Desktop"])
    }

    @Test func aFilled04LibraryUpgradesWithEverythingKept() throws {
        let dir = tempDir()
        _ = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        let queue = try DatabaseQueue(path: dir.appendingPathComponent("library.db").path)
        try LibraryDatabase.migrator.migrate(queue, upTo: "v9-watch-folder")   // what 0.4.0 shipped
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO entry(id, title, added_at, favourite) VALUES (1, 'Hades', 0, 1);
                INSERT INTO entry_file(entry_id, path, kind) VALUES (1, '/Applications/Hades.app', 'app');
                INSERT INTO session(entry_id, started_at, ended_at) VALUES (1, 100, 3700);
                INSERT INTO collection(id, name, created_at) VALUES (1, 'Short', 0);
                INSERT INTO collection_entry(collection_id, entry_id) VALUES (1, 1);
                INSERT INTO watch_folder(path) VALUES ('/Games');
                """)
        }
        let catalogURI = dir.appendingPathComponent("catalog.db").absoluteString + "?mode=ro"
        try queue.inDatabase { try $0.execute(sql: "ATTACH DATABASE ? AS catalog", arguments: [catalogURI]) }
        try LibraryDatabase.migrator.migrate(queue)
        let (entries, shelves, watched) = try queue.read { db in
            (try LibraryStore.entries(db), try LibraryStore.collections(db), try LibraryStore.watchedFolders(db))
        }
        let hades = try #require(entries.first)
        #expect(hades.favourite && hades.playSeconds == 3_600 && hades.status == nil && !hades.customArt)
        #expect(shelves.first?.entries == [1] && watched == ["/Games"])
    }

    @Test func libraryAttachesCatalogReadOnly() throws {
        let dir = tempDir()
        let catalogURL = dir.appendingPathComponent("catalog.db")
        let catalog = try CatalogDatabase.openWriter(at: catalogURL)
        try catalog.write { try $0.execute(sql: "INSERT INTO game(id, name) VALUES (7, 'Hades')") }

        let lib = try LibraryDatabase.open(at: dir.appendingPathComponent("library.db"), catalogURL: catalogURL)
        try lib.write { db in
            try db.execute(sql: "INSERT INTO entry(title, catalog_game_id, added_at) VALUES ('hades.app', 7, 0)")
        }
        try lib.read { db in
            let name = try String.fetchOne(db, sql: "SELECT g.name FROM entry e JOIN catalog.game g ON g.id = e.catalog_game_id")
            #expect(name == "Hades")
        }
        #expect(throws: DatabaseError.self) {
            try lib.write { try $0.execute(sql: "INSERT INTO catalog.game(name) VALUES ('nope')") }
        }
    }
}
