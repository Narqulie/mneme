# Mneme design notes

How Mneme is put together, for anyone changing it.

## Goals

1. Adding a game takes one action: drop it on the window, or let Mneme find it (Moonlight hosts).
2. Wrong metadata is worse than none. Mneme applies a catalog match automatically only when the title matches exactly on the right platform. Anything less is offered, not applied.
3. User data and fetched data live in separate files, so a bad fetch cannot damage the library.
4. The interface follows macOS 26: system sidebar, toolbar and sheets, Liquid Glass on controls only, not on content.

## Storage

All files are in `~/Library/Application Support/Mneme` (`MNEME_HOME` overrides it for development).

| File | Holds | Written by |
| --- | --- | --- |
| `library.db` | Entries, their files and bookmarks, matches, local edits, favourites, collections, play sessions, emulator choices, lookups, suggestions, watched folders | The app |
| `catalog.db` | Games, genres, companies and images fetched from the Steam store and TheGamesDB | Matching only; `library.db` attaches it read-only |
| `art/<sha256>.<ext>` | Downloaded images, named by content hash | Matching |

A match is one row (`match.entry_id → catalog game id`), so fixing a wrong match changes one row. Local edits are rows in `override` that win over catalog values field by field. Reset Edits deletes them.

Schema changes are GRDB migrations in `LibraryDatabase.swift` and `CatalogDatabase.swift`. Don't edit an existing migration. Add a new one.

## Entries and platforms

Every entry has one file with a kind: `app`, `executable`, `rom`, `stream`, `steam` or `heroic`.

- `platform` is nil for Mac apps and executables, a key from `GamePlatform.all` for ROMs, and `stream:<host>` for streamed games.
- A ROM's platform comes from its extension, or for shared types (disc images, archives, `.md`, `.wad`) from the nearest folder named after a system. In a scanned folder an `.m3u` playlist replaces the discs it lists. A ROM with no known system is added without one and stays unmatched until you choose a system.
- Mneme reads streamed games from Moonlight, which fills its list when it talks to a Sunshine host: moonlight-qt's preferences (`~/Library/Preferences/com.moonlight-stream.Moonlight.plist`, read-only). The stored path is `moonlight://<host uuid>/<app name>`; the host name lives only in `platform`, so a host rename updates it on the next import. Removing a game records its path in `dismissed`, so a Moonlight or Steam import, or a watched-folder rescan, skips it. Adding it again by hand clears that.
- Steam games come from the Steam client's `steamapps/libraryfolders.vdf` and `appmanifest_<id>.acf` files (installed when `StateFlags` has bit 4). The path is `steam://rungameid/<id>`, and matching uses the app id directly. A game whose app was already added from its Steam folder is not added twice.
- Heroic games come from `~/Library/Application Support/heroic`: GOG from `gog_store/installed.json` (titles from `store_cache/gog_library.json`), Epic from `legendaryConfig/legendary/installed.json`. DLC is skipped. The path is `heroic://launch/<gog|legendary>/<app name>` and matching goes by title.
- Backlog status (`entry.status`, `status_at`) is Playing, Finished, Dropped or Wishlist. Play marks a game with no status, or on the wishlist, as Playing.
- `custom_art` holds a cover or hero the user chose (a file or a SteamGridDB pick, stored in the art cache by sha256); it wins over catalog art.
- Files carry a bookmark (written when added, backfilled at launch for older entries). At launch and when Mneme comes to the front, a missing app or file is looked up through its bookmark, so a move or rename on the same disk keeps the entry. Watched folders (`watch_folder`) are rescanned at the same times.
- Streaming hosts come from Moonlight. Sunshine's `/serverinfo` on port 47989 answers without pairing, so any answer means the host is up. Wake sends a Wake-on-LAN packet to the MAC address Moonlight recorded.

## Matching

`MetadataSync` looks up entries that have no match and no recorded lookup.

1. Mac and streamed games: search the Steam store (`storesearch`, no key) and take a listing whose title matches exactly after normalising, or matches the title without its edition suffix. Its details come from `appdetails`, its art from the Steam CDN (`library_600x900.jpg`, `library_hero.jpg`, else the store header). A full-title hit is tried before a base-title hit, and the name in the details must match too. A Steam rate limit pauses Steam for the rest of the run and leaves those games pending. ROMs skip this step.
2. Search TheGamesDB by title and take an exact match after normalising (case, accents, punctuation, a leading "The", roman numerals) on the entry's platforms: Mac OS and PC for apps and streamed games, the system's listings for a ROM.
   With no match and an edition suffix ("Enhanced Edition", "Remastered"), search once more for the base title.
3. If that also fails, record the miss and keep up to five similar titles from both searches (letter-pair similarity of 0.6 or more) as Possible Matches on the game page. Change Game… searches both sources by hand.

Catalog games carry the id of their source (`game.tgdb_id` or `game.steam_id`). Without a TheGamesDB key only Steam is asked: ROMs wait, and a Steam miss is recorded with source `steam`, to be asked again once a key is saved. ROM searches are limited to the system's TheGamesDB platforms. Per run, a refusal (rate limit, used-up allowance) pauses that source only, an offline error ends the run quietly, and any other error skips that one game. Remove Match clears a match and keeps the game out of automatic matching. Lookups stop before the TheGamesDB monthly allowance runs out. Match Again on one game tries a title you corrected first, then the original. Match Games Again (⇧⌘R) clears recorded misses and retries them. Automatic matching never replaces a game picked by hand (`state = override`).

## Launching

`LaunchPlan.make` decides what Play does before anything runs, so a failure can say why:

- Mac app or executable: open it.
- Steam or Heroic game: open its `steam://` or `heroic://` link; the launcher starts it.
- ROM: the emulator chosen for its system if still installed, else the first installed one in `GamePlatform.emulators` (standalone app, RetroArch core, OpenEmu).
- Streamed game: Moonlight, which starts it directly: `Moonlight stream <host uuid> <app name>`.

Apps start through Launch Services (RetroArch and moonlight-qt as a new instance with arguments), never a shell. Each launch opens a `session`; it ends when the app that runs the game quits, or when another game starts in that app. Only finished sessions count towards play time, so a game opened in Terminal, or one still running when Mneme quits, adds nothing.

`dismissed(path, title)` holds games removed by hand. Settings > Library lists them (a file that is gone is left out) and Restore deletes the row, then adds the game again: a file through `add`, a Moonlight, Steam or Heroic game through its importer, whatever the import switches say. The switches (`importSteam`, `importHeroic` in UserDefaults, on by default) only stop the automatic import at start and when Mneme comes to the front.

## Interface

- `ContentView`: sidebar (library lists, then platforms when there is more than one), grid, game pages through a navigation stack.
- `LibraryGrid`: featured banner and cover grid. Sort and the genre filter are toolbar menus; the list publishes them (`LibraryViewOptions`) so the View menu has the same two. Nothing sits at the bottom of the window.
- `GameDetail`: hero art with `backgroundExtensionEffect`, one tinted control (Play), details on materials.
- Every per-game action is listed once, in `GameMenuItems`, for a cover's context menu, the More button and the Game menu (driven by a focused value from the open page). Shortcuts show in the menu bar only.
- Liquid Glass is for controls and navigation: the toolbar, the sidebar, Play, the heart under the pointer, couch mode's shelf buttons, the toast and the drop hint. Badges and tiles in the content use standard materials.
- Sync progress shows at the foot of the sidebar. Cover size, the open list and each list's sort order are kept in user defaults; Reduce Motion turns off the hover and couch-mode animations.
- `CouchMode`: a full-screen overlay with shelves and one row of covers, driven by `CouchInput` from the keyboard, the pointer or `GameController` (d-pad, left stick, A, B, Y, shoulders, Menu). It is always dark, and its hints use the controller's own symbols (`sfSymbolsName`).
- `Spotlight`: every game is a Core Spotlight item; the app delegate opens its page when it is chosen. `mneme://game/<title>` and `mneme://play/<title>` do the same from links and Shortcuts. Siri phrases would need App Intents metadata, which a SwiftPM build does not produce.

## Tests

`swift test` runs the Core tests: database setup, scanning, platform detection, launch plans, Moonlight import, title matching and the sync against a stubbed TheGamesDB. The app target has no tests, so check it by running it.
