<p align="center"><img src="docs/images/icon.png" width="128" alt="Mneme icon"></p>

# Mneme

Mneme is a game library for macOS 26. It keeps your Mac games, your Steam, GOG and Epic games, your ROMs and the games your gaming PC streams through Sunshine in one window. Box art and descriptions come from the Steam store and TheGamesDB, and one click starts any game.

![Library](docs/images/library.png)

## Install

```bash
brew install --cask narqulie/tap/mneme
```

Mneme needs macOS 26 (Tahoe) on Apple silicon. It is signed with a Developer ID and notarized by Apple. You can also download the zip from [Releases](https://github.com/Narqulie/mneme/releases).

## What it does

- **Mac games.** Drop `.app` bundles, executables or whole folders on the window, or use Add Games (⌘O). Mneme searches folders for apps and ROMs and skips loose helper binaries.
- **ROMs.** The system comes from the file type (`.sfc`, `.gba`, `.z64` and others) or, for disc images and archives, from a folder named after the system (`PS1/Crash.cue`). Each system uses the first installed emulator: a standalone app such as Dolphin, DuckStation or mGBA, a RetroArch core, or OpenEmu. You can pick another one per system.
- **Steam games.** Games installed through the Steam client on the Mac are added when Mneme starts, matched by their Steam app id, and started through Steam.
- **GOG and Epic games.** Games installed with [Heroic Games Launcher](https://heroicgameslauncher.com) are added the same way and started through Heroic.
- **Games streamed from Sunshine.** Each time Mneme starts it reads the games that [Moonlight Enhanced](https://github.com/skyhua0224/moonlight-macos-enhanced) or [Moonlight](https://moonlight-stream.org) lists for your paired PC, with Sunshine's box art. With Moonlight Enhanced, Play opens it on the host you used last and copies the game's title for its search field, because Moonlight Enhanced cannot yet be told which game to start. With Moonlight alone, Play starts the game directly (`Moonlight stream <host> <game>`). A streamed game you remove stays removed.
- **Is the PC on?** The sidebar shows a streaming host in green when Sunshine answers. Wake (right-click the host, or on a game page) sends a Wake-on-LAN packet, and Play wakes a sleeping host first. The PC's network card needs Wake-on-LAN turned on, and macOS asks once for Local Network access.
- **Collections.** Your own shelves next to Favourites: right-click a cover, or use More on a game page.
- **Backlog.** Mark a game Playing, Finished, Dropped or Wishlist (right-click a cover, or More on a game page). The sidebar lists each status in use, a finished game shows its date, and Play marks a new game Playing.
- **Your own art.** Drop an image on a game page's cover, or use More > Change Art… to set a cover or hero from a file. With a free SteamGridDB key in Settings, Change Art… also lists community covers and banners to pick from.
- **Play time.** A session runs from Play until the app that runs the game quits. The library opens with Continue Playing, and each game page shows its total. A stream through Moonlight Enhanced counts until you quit Moonlight Enhanced or start another game in it. Games opened in Terminal, and games still running when Mneme quits, are not counted.
- **Spotlight and links.** Every game is in Spotlight; choosing one opens its page. `mneme://play/<title>` starts a game and `mneme://game/<title>` opens its page, so a Shortcut with Open URL can start a game.
- **Couch mode.** View > Couch Mode (⇧⌘F), or the Menu button on a controller, fills the screen with big art and one row of covers. Use a controller or the keyboard: left and right pick a game, up and down or the shoulder buttons switch shelves, A or Return plays, Y or Space adds a favourite, B or Esc leaves. The hints at the bottom show the connected controller's own buttons, and the pointer works too: click a cover to pick it, click it again to play.
- **Moved games and watched folders.** A game moved or renamed on the same disk is found again, with its favourites, edits and play time. One that is gone shows Missing. Folders you watch (Settings) add their new games when Mneme starts or comes to the front.
- **Box art and details.** Mac and streamed games are looked up on the Steam store first, then on [TheGamesDB](https://thegamesdb.net). ROMs use TheGamesDB only. Mneme applies a match only when the title matches exactly on the right platform (Mac or PC for Mac and streamed games, the console for a ROM). When there is none, the game page lists Possible Matches and you can apply one with a click. Change Game… searches by hand, Remove Match clears a wrong one, and Edit Details (⌘I) changes any field locally without touching the catalog.
- **Finding things.** Favourites, Recently Played, Continue Playing, your collections, Needs a Look (games with no match), one list per platform, sorting and a genre filter in the toolbar, and View > Zoom In and Zoom Out for the cover size. Mneme opens on the list and cover size you used last.

| Game page | ROM settings |
| --- | --- |
| ![Game page](docs/images/game.png) | ![ROM settings](docs/images/rom.png) |
| **Possible matches** | **Edit details** |
| ![Possible matches](docs/images/suggestions.png) | ![Edit details](docs/images/edit.png) |

![Couch mode](docs/images/couch.jpg)

## Keyboard

| Keys | Action |
| --- | --- |
| ⌘O | Add games |
| ⌘↩ | Play the open game |
| ⌘D | Add to or remove from Favourites |
| ⌘I | Edit details |
| ⌘⌫ | Remove from library (the file stays) |
| ⇧⌘R | Match games again |
| ⌘N | New collection |
| ⌘+ / ⌘− | Larger or smaller covers |
| ⇧⌘F | Couch mode |

## TheGamesDB key

Steam needs no key. ROMs, and games Steam doesn't list, need a TheGamesDB API key. Request one on the [TheGamesDB forum](https://forums.thegamesdb.net), then paste it in Settings (⌘,). Mneme stores it in your Keychain. A public key allows a limited number of lookups per month. Mneme looks each game up once, stops before the allowance runs out and shows how many lookups are left.

## What leaves your Mac

Mneme sends the title of each game you add (including Sunshine entries and any app you add) to store.steampowered.com and, with a key, api.thegamesdb.net, and downloads images from their servers. While Mneme is in front it checks once a minute whether your streaming PC is on, by asking Sunshine at the addresses Moonlight saved for it, and it sends Wake-on-LAN when you ask or press Play on a sleeping PC. With a SteamGridDB key, a title you search for in Change Art… goes to steamgriddb.com. Nothing else is sent. It reads Moonlight Enhanced's and Moonlight's local game lists and the Steam client's app manifests and Heroic's installed-game lists, without changing them.

## Where things are kept

Everything is in `~/Library/Application Support/Mneme`: `library.db` (your games, edits, favourites, collections, play sessions), `catalog.db` (the Steam and TheGamesDB data Mneme has fetched) and `art/` (cached images). Removing a game from the library never deletes the game itself.

## Build from source

See [docs/design.md](docs/design.md) for how storage, matching and launching work.

```bash
swift test
VERSION=0.5.1 scripts/bundle.sh   # builds dist/Mneme.app
```

You need Xcode 26 or later for the macOS 26 SDK and `actool`, which compiles the Icon Composer icon in `Resources/AppIcon.icon`. For development, `MNEME_HOME=<dir>` keeps the databases elsewhere and `MNEME_TGDB_KEY` supplies the key without the Keychain.

Releases are made with [`scripts/release.sh 1.2.3`](scripts/release.sh) on a Mac that has the Developer ID certificate. It tests, builds, signs, notarizes and staples the app, tags the release, attaches `Mneme-1.2.3.zip` to it and updates the cask in [Narqulie/homebrew-tap](https://github.com/Narqulie/homebrew-tap).

## Limits

- Released versions of Moonlight Enhanced cannot be told which game to start, so Play stops at its host page and copies the game's name. Mneme starts the game directly once Moonlight Enhanced handles `moonlight-enhanced://launch` links ([proposed](https://github.com/skyhua0224/moonlight-macos-enhanced/issues/143)).
- Play time runs until the app that runs the game quits. An emulator or Moonlight Enhanced left open keeps counting, and so does a Mac that sleeps with the game open. Steam and Heroic games, and games opened in Terminal, are not counted.
- A removed streamed, Steam or Heroic game cannot be brought back from the app yet. A removed app or ROM comes back when you add it again by hand.
- Steam and Heroic games are imported on every start, with no setting to turn that off.
- `mneme://play/<title>` links start a game from any app or web page that opens them, after macOS asks.

## License

MIT. Game data and images come from the Steam store and TheGamesDB and belong to their owners.
