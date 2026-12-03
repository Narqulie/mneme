import Foundation
import GRDB

/// Game data fetched from the Steam store and TheGamesDB. The app writes it during matching; library.db attaches it read-only.
public enum CatalogDatabase {
    public static func openWriter(at url: URL) throws -> DatabasePool {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        let pool = try DatabasePool(path: url.path, configuration: config)
        try migrator.migrate(pool)
        return pool
    }

    static var migrator: DatabaseMigrator {
        var schema = DatabaseMigrator()
        schema.registerMigration("v1") { db in
            try db.create(table: "game") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull()
                table.column("slug", .text)
                table.column("summary", .text)
                table.column("first_release", .integer)      // unix seconds
                table.column("igdb_id", .integer).unique()
                table.column("raw", .text)                   // source JSON, so mapping can change without re-crawl
            }
            try db.create(table: "platform") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull()
                table.column("family", .text)
                table.column("igdb_id", .integer).unique()
            }
            try db.create(table: "game_platform") { table in
                table.column("game_id", .integer).notNull().references("game", onDelete: .cascade)
                table.column("platform_id", .integer).notNull().references("platform", onDelete: .cascade)
                table.column("release_date", .integer)
                table.column("region", .text)
                table.primaryKey(["game_id", "platform_id"])
            }
            try db.create(table: "genre") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull().unique()
            }
            try db.create(table: "company") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull().unique()
            }
            try db.create(table: "game_genre") { table in
                table.column("game_id", .integer).notNull().references("game", onDelete: .cascade)
                table.column("genre_id", .integer).notNull().references("genre", onDelete: .cascade)
                table.primaryKey(["game_id", "genre_id"])
            }
            try db.create(table: "game_company") { table in
                table.column("game_id", .integer).notNull().references("game", onDelete: .cascade)
                table.column("company_id", .integer).notNull().references("company", onDelete: .cascade)
                table.column("role", .text).notNull().defaults(to: "")
                table.primaryKey(["game_id", "company_id", "role"])
            }
            try db.create(table: "art") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("game_id", .integer).notNull().references("game", onDelete: .cascade)
                table.column("kind", .text).notNull()        // cover | hero | screenshot | logo
                table.column("url", .text).notNull()
                table.column("sha256", .text)                // set once downloaded to the art cache
                table.column("width", .integer)
                table.column("height", .integer)
            }
            try db.create(index: "art_game", on: "art", columns: ["game_id", "kind"])
            try db.create(table: "external_id") { table in
                table.column("game_id", .integer).notNull().references("game", onDelete: .cascade)
                table.column("source", .text).notNull()      // steam | gog | wikidata ...
                table.column("value", .text).notNull()
                table.primaryKey(["source", "value", "game_id"])
            }
            try db.create(index: "external_id_lookup", on: "external_id", columns: ["source", "value"])
            try db.create(table: "rom_hash") { table in
                table.column("game_id", .integer).references("game", onDelete: .cascade)
                table.column("platform_id", .integer).references("platform", onDelete: .cascade)
                table.column("crc32", .text)
                table.column("sha1", .text)
                table.column("name", .text)
            }
            try db.create(index: "rom_hash_sha1", on: "rom_hash", columns: ["sha1"])
            try db.create(index: "rom_hash_crc32", on: "rom_hash", columns: ["crc32"])
            // Crawl progress: one cursor per source and platform, so a crawl resumes where it stopped.
            try db.create(table: "crawl_cursor") { table in
                table.column("source", .text).notNull()
                table.column("scope", .text).notNull()
                table.column("cursor", .text).notNull()
                table.column("updated_at", .integer).notNull()
                table.primaryKey(["source", "scope"])
            }
            // External-content FTS5: indexes game rows without copying them.
            try db.create(virtualTable: "game_fts", using: FTS5()) { table in
                table.synchronize(withTable: "game")
                table.tokenizer = .unicode61()
                table.column("name")
                table.column("summary")
            }
            try db.create(virtualTable: "game_trigram", using: FTS5()) { table in
                table.synchronize(withTable: "game")
                table.tokenizer = FTS5TokenizerDescriptor(components: ["trigram"])
                table.column("name")
            }
        }
        schema.registerMigration("v2-tgdb") { db in
            try db.alter(table: "game") { $0.add(column: "tgdb_id", .integer) }
            try db.create(index: "game_tgdb", on: "game", columns: ["tgdb_id"], unique: true)
            try db.alter(table: "platform") { $0.add(column: "tgdb_id", .integer) }
            try db.create(index: "platform_tgdb", on: "platform", columns: ["tgdb_id"], unique: true)
            // Id -> name lists a source publishes (genres, developers, publishers), fetched once.
            try db.create(table: "source_ref") { table in
                table.column("source", .text).notNull()
                table.column("kind", .text).notNull()
                table.column("id", .integer).notNull()
                table.column("name", .text).notNull()
                table.primaryKey(["source", "kind", "id"])
            }
        }
        schema.registerMigration("v3-steam") { db in
            try db.alter(table: "game") { $0.add(column: "steam_id", .integer) }
            try db.create(index: "game_steam", on: "game", columns: ["steam_id"], unique: true)
        }
        schema.registerMigration("v4-tidy") { db in
            // Planned for a bulk crawler that was never built; the search triggers ran on every game write.
            for fts in ["game_fts", "game_trigram"] {
                try db.dropFTS5SynchronizationTriggers(forTable: fts)
                try db.drop(table: fts)
            }
            for table in ["external_id", "rom_hash", "crawl_cursor"] { try db.drop(table: table) }
        }
        return schema
    }
}
