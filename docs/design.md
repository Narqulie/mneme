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
| `library.db` | Entries, their files, matches, local edits, favourites, launches, emulator choices, lookups, suggestions | The app |
| `catalog.db` | Games, platforms, genres, companies and images fetched from the Steam store and TheGamesDB | Matching only; `library.db` attaches it read-only |
| `art/<sha256>.<ext>` | Downloaded images, named by content hash | Matching |

A match is one row (`match.entry_id → catalog game id`), so fixing a wrong match changes one row. Local edits are rows in `override` that win over catalog values field by field. Reset Edits deletes them.

Schema changes are GRDB migrations in `LibraryDatabase.swift` and `CatalogDatabase.swift`. Don't edit an existing migration. Add a new one.

## Entries and platforms

Every entry has one file with a kind: `app`, `executable`, `rom` or `stream`.

- `platform` is nil for Mac apps and executables, a key from `GamePlatform.all` for ROMs, and `stream:<host>` for streamed games.
- A ROM's platform comes from its extension, or for shared types (disc images, archives, `.md`, `.wad`) from the nearest folder named after a system. A ROM with no known system is added without one and stays unmatched until you choose a system.
- Mneme reads streamed games from the Moonlight clients, which fill their lists when they talk to a Sunshine host: Moonlight Enhanced's Core Data store (`~/Library/Application Support/Moonlight/Moonlight_macOS.sqlite`, tables `ZHOST` and `ZAPP`, read-only) and moonlight-qt's preferences (`com.moonlight-stream.Moonlight.plist`). A game both know is taken once, from Moonlight Enhanced. The stored path is `moonlight://<host uuid>/<app name>`; the host name lives only in `platform`, so a host rename updates it on the next import. Removing a streamed game records its path in `dismissed` so the next import skips it.

## Matching

`MetadataSync` looks up entries that have no match and no recorded lookup.

1. Mac and streamed games: search the Steam store (`storesearch`, no key) and take a listing whose title matches exactly after normalising, or matches the title without its edition suffix. Its details come from `appdetails`, its art from the Steam CDN (`library_600x900.jpg`, `library_hero.jpg`, else the store header). A full-title hit is tried before a base-title hit, and the name in the details must match too. A Steam rate limit pauses Steam for the rest of the run and leaves those games pending. ROMs skip this step.
2. Search TheGamesDB by title and take an exact match after normalising (case, accents, punctuation, a leading "The", roman numerals) on the entry's platforms: Mac OS and PC for apps and streamed games, the system's listings for a ROM.
   With no match and an edition suffix ("Enhanced Edition", "Remastered"), search once more for the base title.
3. If that also fails, record the miss and keep up to five similar titles (letter-pair similarity of 0.6 or more) as suggestions, shown on the game page.

Catalog games carry the id of their source (`game.tgdb_id` or `game.steam_id`). Without a TheGamesDB key only Steam is asked: ROMs wait, and a Steam miss is recorded with source `steam`, to be asked again once a key is saved. ROM searches are limited to the system's TheGamesDB platforms. Per run, a refusal (rate limit, used-up allowance) pauses that source only, an offline error ends the run quietly, and any other error skips that one game. Remove Match clears a match and keeps the game out of automatic matching. Lookups stop before the TheGamesDB monthly allowance runs out. Match Games Again (⇧⌘R) clears recorded misses and retries them. Automatic matching never replaces a game picked by hand (`state = override`).

## Launching

`LaunchPlan.make` decides what Play does before anything runs, so a failure can say why:

- Mac app or executable: open it.
- ROM: the emulator chosen for its system if still installed, else the first installed one in `GamePlatform.emulators` (standalone app, RetroArch core, OpenEmu).
- Streamed game: Moonlight Enhanced if installed. It has no URL scheme or command line, so Mneme opens it (it shows the host used last) and copies the title for its search field. Otherwise moonlight-qt: `Moonlight stream <host uuid> <app name>`.

Processes get argument arrays, never a shell. Mneme records each launch in `session` for Recently Played.

## Interface

- `ContentView`: sidebar (library lists, then platforms when there is more than one), grid, game pages through a navigation stack.
- `LibraryGrid`: featured banner, cover grid, genre filter bar in the bottom safe area.
- `GameDetail`: hero art with `backgroundExtensionEffect`, one tinted control (Play), details on materials.
- Every per-game action is also in the Game menu with a shortcut, driven by a focused value from the open game page.

## Tests

`swift test` runs the Core tests: database setup, scanning, platform detection, launch plans, Moonlight import, title matching and the sync against a stubbed TheGamesDB. The app target has no tests, so check it by running it.
