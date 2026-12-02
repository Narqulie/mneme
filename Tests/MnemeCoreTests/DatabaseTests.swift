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

    @Test func catalogMigratesAndSearches() throws {
        let dir = tempDir()
        let pool = try CatalogDatabase.openWriter(at: dir.appendingPathComponent("catalog.db"))
        try pool.write { db in
            try db.execute(sql: "INSERT INTO game(name, summary) VALUES ('The Legend of Zelda', 'Hyrule adventure')")
        }
        try pool.read { db in
            let fts = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM game_fts WHERE game_fts MATCH 'zelda'")
            let tri = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM game_trigram WHERE game_trigram MATCH 'eld'")
            #expect(fts == 1)
            #expect(tri == 1)
        }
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
