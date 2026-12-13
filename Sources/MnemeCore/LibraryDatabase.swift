import Foundation
import GRDB

/// The user's data: games and their files, matches, local edits, favourites, launches.
public enum LibraryDatabase {
    /// Opens `library.db` and attaches `catalogURL` read-only as `catalog` for joins.
    /// The catalog file must exist: create it first with `CatalogDatabase.openWriter`.
    public static func open(at url: URL, catalogURL: URL) throws -> DatabasePool {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        // A file URL percent-encodes spaces ("Application Support") the way SQLite URI names need.
        let catalogURI = catalogURL.absoluteString + "?mode=ro"
        config.prepareDatabase { db in
            try db.execute(sql: "ATTACH DATABASE ? AS catalog", arguments: [catalogURI])
        }
        let pool = try DatabasePool(path: url.path, configuration: config)
        try migrator.migrate(pool)
        return pool
    }

    static var migrator: DatabaseMigrator {
        var schema = DatabaseMigrator()
        schema.registerMigration("v1") { db in
            try db.create(table: "entry") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("catalog_game_id", .integer)     // points into catalog.db; no FK across files
                table.column("title", .text).notNull()
                table.column("platform_id", .integer)
                table.column("added_at", .integer).notNull()
                table.column("favourite", .boolean).notNull().defaults(to: false)
                table.column("notes", .text)
            }
            try db.create(table: "entry_file") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.column("path", .text).notNull()
                table.column("kind", .text).notNull()          // EntryKind
                table.column("bookmark", .blob)                // finds the file again after a move
                table.column("hash", .text)
            }
            try db.create(table: "launch_profile") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("entry_id", .integer).references("entry", onDelete: .cascade)
                table.column("platform_id", .integer)
                table.column("kind", .text).notNull()          // app | steam | command
                table.column("command", .text)
                table.column("args", .text)
            }
            try db.create(table: "match") { table in
                table.column("entry_id", .integer).notNull().primaryKey().references("entry", onDelete: .cascade)
                table.column("catalog_game_id", .integer).notNull()
                table.column("confidence", .double).notNull()
                table.column("method", .text).notNull()        // external_id | hash | title
                table.column("state", .text).notNull()         // auto | confirmed | override
            }
            try db.create(table: "override") { table in
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.column("field", .text).notNull()
                table.column("value", .text)
                table.primaryKey(["entry_id", "field"])
            }
            try db.create(table: "session") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.column("started_at", .integer).notNull()
                table.column("ended_at", .integer)
            }
            try db.create(table: "collection") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull().unique()
            }
            try db.create(table: "collection_entry") { table in
                table.column("collection_id", .integer).notNull().references("collection", onDelete: .cascade)
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.primaryKey(["collection_id", "entry_id"])
            }
        }
        schema.registerMigration("v2-lookup") { db in
            // One row per entry and source once a metadata lookup has run, so a miss is not retried
            // on every launch (TheGamesDB allows about 1,000 requests a month).
            try db.create(table: "lookup") { table in
                table.column("entry_id", .integer).notNull().primaryKey().references("entry", onDelete: .cascade)
                table.column("source", .text).notNull()
                table.column("tried_at", .integer).notNull()
                table.column("outcome", .text).notNull()     // matched | no_match
            }
        }
        schema.registerMigration("v3-suggestion") { db in
            // Close but not exact TheGamesDB listings for an entry with no match, kept from the search
            // that missed so a person can pick one without another lookup.
            try db.create(table: "suggestion") { table in
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.column("rank", .integer).notNull()
                table.column("score", .double).notNull()
                table.column("game_json", .text).notNull()
                table.column("platform_name", .text)
                table.column("image_base", .text).notNull()
                table.column("cover_file", .text)
                table.primaryKey(["entry_id", "rank"])
            }
        }
        schema.registerMigration("v4-platform") { db in
            // ROMs and streamed games. platform: a GamePlatform key or stream:<host>; nil for Mac apps.
            // local_cover: art that came with the game (Moonlight box art), used when the catalog has none.
            try db.alter(table: "entry") { table in
                table.add(column: "platform", .text)
                table.add(column: "local_cover", .text)
            }
            // The emulator picked for a platform. No row: the first installed one in GamePlatform order.
            try db.create(table: "emulator") { table in
                table.column("platform", .text).notNull().primaryKey()
                table.column("choice", .text).notNull()          // JSON-encoded Emulator
            }
            // Streamed games removed by hand, so the next Moonlight import does not bring them back.
            try db.create(table: "dismissed") { table in
                table.column("path", .text).notNull().primaryKey()
            }
        }
        schema.registerMigration("v5-tidy") { db in
            // Tables planned in v1 and never used. Launches are in session; kinds and methods are in the
            // comments of v4 and below: match.method title | manual. Kinds: EntryKind.
            try db.drop(table: "launch_profile")
            try db.drop(table: "collection_entry")
            try db.drop(table: "collection")
            try db.create(index: "entry_file_path", on: "entry_file", columns: ["path"], unique: true)
            try db.create(index: "session_entry", on: "session", columns: ["entry_id"])
        }
        schema.registerMigration("v6-stream-path") { db in
            // Streamed game paths no longer carry the host name (?host=…), so a host rename keeps them.
            // A host renamed under 0.1.0 left the same game twice; both strip to one path. The first keeps it,
            // the other copies are removed with everything that hangs off them (cascades do not run here).
            for table in ["entry_file", "dismissed"] {
                try db.execute(sql: """
                    UPDATE OR IGNORE \(table) SET path = substr(path, 1, instr(path, '?') - 1)
                    WHERE path LIKE 'moonlight://%' AND instr(path, '?') > 0
                    """)
            }
            try db.execute(sql: "DELETE FROM dismissed WHERE path LIKE 'moonlight://%?%'")
            let leftovers = "SELECT entry_id FROM entry_file WHERE path LIKE 'moonlight://%?%'"
            for table in ["match", "override", "lookup", "session", "suggestion"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE entry_id IN (\(leftovers))")
            }
            try db.execute(sql: "DELETE FROM entry WHERE id IN (\(leftovers))")
            try db.execute(sql: "DELETE FROM entry_file WHERE path LIKE 'moonlight://%?%'")
        }
        schema.registerMigration("v7-suggestion-source") { db in
            // Possible Matches can come from Steam too; the listing JSON is read by source.
            try db.alter(table: "suggestion") { $0.add(column: "source", .text).notNull().defaults(to: "tgdb") }
        }
        schema.registerMigration("v8-collections") { db in
            // The user's own shelves. A game can be on any number of them; removing either side cascades.
            try db.create(table: "collection") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("name", .text).notNull()
                table.column("created_at", .integer).notNull()
            }
            try db.create(table: "collection_entry") { table in
                table.column("collection_id", .integer).notNull().references("collection", onDelete: .cascade)
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.primaryKey(["collection_id", "entry_id"])
            }
        }
        schema.registerMigration("v9-watch-folder") { db in
            // Folders rescanned at launch and when Mneme comes to the front.
            try db.create(table: "watch_folder") { $0.column("path", .text).primaryKey() }
        }
        schema.registerMigration("v10-status") { db in
            // Backlog status and when it was set (for Finished: the finish date).
            try db.alter(table: "entry") { table in
                table.add(column: "status", .text)
                table.add(column: "status_at", .integer)
            }
        }
        schema.registerMigration("v11-custom-art") { db in
            // Art the user chose (a file, or a SteamGridDB pick); it wins over catalog art.
            try db.create(table: "custom_art") { table in
                table.column("entry_id", .integer).notNull().references("entry", onDelete: .cascade)
                table.column("kind", .text).notNull()      // cover | hero
                table.column("sha256", .text).notNull()
                table.primaryKey(["entry_id", "kind"])
            }
        }
        schema.registerMigration("v12-dismissed-title") { db in
            // The name shown in Settings > Removed Games. Rows from before have none; the path stands in.
            try db.alter(table: "dismissed") { $0.add(column: "title", .text) }
        }
        return schema
    }
}
