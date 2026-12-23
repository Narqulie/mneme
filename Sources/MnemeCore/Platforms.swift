import Foundation

/// A system a ROM runs on. Mac apps and executables have no platform (nil in library.db).
/// Streamed games use a `stream:<host>` key instead (see `StreamAddress.platform`).
public struct GamePlatform: Sendable, Hashable, Identifiable {
    public let key: String
    public let name: String
    /// TheGamesDB platform ids an automatic match may come from.
    public let tgdb: Set<Int>
    /// File types that can only be this system.
    public let extensions: Set<String>
    /// Folder names that place shared file types (iso, cue, chd, zip, …) on this system.
    public let folders: Set<String>
    /// Emulators that run it, best first. The first installed one is the default.
    public let emulators: [Emulator]
    public var id: String { key }

    init(_ key: String, _ name: String, tgdb: Set<Int>, ext: Set<String> = [], folders: Set<String>,
         _ emulators: [Emulator]) {
        self.key = key; self.name = name; self.tgdb = tgdb; self.extensions = ext
        self.folders = folders; self.emulators = emulators
    }

    public static let all: [GamePlatform] = [
        .init("nes", "NES", tgdb: [7, 4936], ext: ["nes", "fds", "unf"], folders: ["nes", "famicom"],
              [.retroArch("mesen"), .retroArch("nestopia"), .openEmu]),
        .init("snes", "Super Nintendo", tgdb: [6], ext: ["sfc", "smc"], folders: ["snes", "super nintendo", "super famicom"],
              [.retroArch("snes9x"), .retroArch("bsnes"), .openEmu]),
        .init("n64", "Nintendo 64", tgdb: [3], ext: ["n64", "z64", "v64"], folders: ["n64", "nintendo 64"],
              [.retroArch("mupen64plus_next"), .openEmu]),
        .init("gb", "Game Boy", tgdb: [4], ext: ["gb"], folders: ["gb", "game boy"],
              [.retroArch("gambatte"), .retroArch("sameboy"), .openEmu]),
        .init("gbc", "Game Boy Color", tgdb: [41], ext: ["gbc"], folders: ["gbc", "game boy color"],
              [.retroArch("gambatte"), .retroArch("sameboy"), .openEmu]),
        .init("gba", "Game Boy Advance", tgdb: [5], ext: ["gba"], folders: ["gba", "game boy advance"],
              [.app("mGBA"), .retroArch("mgba"), .openEmu]),
        .init("nds", "Nintendo DS", tgdb: [8], ext: ["nds"], folders: ["nds", "ds", "nintendo ds"],
              [.app("melonDS"), .retroArch("melonds"), .retroArch("desmume"), .openEmu]),
        .init("3ds", "Nintendo 3DS", tgdb: [4912], ext: ["3ds", "cci", "cia"], folders: ["3ds", "nintendo 3ds"],
              [.app("Azahar"), .app("Lime3DS"), .app("Citra")]),
        .init("gamecube", "GameCube", tgdb: [2], ext: ["gcm", "gcz"], folders: ["gc", "gamecube", "ngc"],
              [.app("Dolphin"), .retroArch("dolphin")]),
        .init("wii", "Wii", tgdb: [9], ext: ["wbfs"], folders: ["wii"], [.app("Dolphin")]),
        .init("switch", "Nintendo Switch", tgdb: [4971], ext: ["nsp", "xci"], folders: ["switch", "nintendo switch"],
              [.app("Ryujinx"), .app("Eden")]),
        .init("genesis", "Sega Genesis", tgdb: [18, 36], ext: ["gen", "smd"],
              folders: ["genesis", "mega drive", "megadrive", "md"], [.retroArch("genesis_plus_gx"), .openEmu]),
        .init("sms", "Master System", tgdb: [35], ext: ["sms"], folders: ["sms", "master system"],
              [.retroArch("genesis_plus_gx"), .openEmu]),
        .init("gamegear", "Game Gear", tgdb: [20], ext: ["gg"], folders: ["gg", "game gear"],
              [.retroArch("genesis_plus_gx"), .openEmu]),
        .init("32x", "Sega 32X", tgdb: [33], ext: ["32x"], folders: ["32x"], [.retroArch("picodrive"), .openEmu]),
        .init("segacd", "Sega CD", tgdb: [21], folders: ["segacd", "sega cd", "mega cd"],
              [.retroArch("genesis_plus_gx"), .openEmu]),
        .init("saturn", "Sega Saturn", tgdb: [17], folders: ["saturn", "sega saturn"],
              [.retroArch("mednafen_saturn"), .openEmu]),
        .init("dreamcast", "Dreamcast", tgdb: [16], ext: ["gdi", "cdi"], folders: ["dreamcast", "dc"],
              [.app("Flycast"), .retroArch("flycast")]),
        .init("pce", "TurboGrafx-16", tgdb: [34, 4955], ext: ["pce"], folders: ["pce", "turbografx", "pc engine"],
              [.retroArch("mednafen_pce_fast"), .openEmu]),
        .init("psx", "PlayStation", tgdb: [10], ext: ["pbp"], folders: ["psx", "ps1", "playstation"],
              [.app("DuckStation"), .retroArch("swanstation"), .retroArch("mednafen_psx_hw"), .openEmu]),
        .init("ps2", "PlayStation 2", tgdb: [11], folders: ["ps2", "playstation 2"], [.app("PCSX2")]),
        .init("psp", "PSP", tgdb: [13], ext: ["cso"], folders: ["psp"], [.app("PPSSPP"), .retroArch("ppsspp")]),
        .init("atari2600", "Atari 2600", tgdb: [22], ext: ["a26"], folders: ["atari 2600", "2600"],
              [.retroArch("stella"), .openEmu]),
        .init("lynx", "Atari Lynx", tgdb: [4924], ext: ["lnx"], folders: ["lynx"], [.retroArch("handy"), .openEmu]),
        .init("virtualboy", "Virtual Boy", tgdb: [4918], ext: ["vb"], folders: ["virtual boy", "virtualboy"],
              [.retroArch("mednafen_vb"), .openEmu]),
        .init("wonderswan", "WonderSwan", tgdb: [4925, 4926], ext: ["ws", "wsc"], folders: ["wonderswan"],
              [.retroArch("mednafen_wswan"), .openEmu]),
    ]

    /// Disc images and archives used by many systems: their folder decides the platform.
    /// .md (Markdown) and .wad (Doom) are too common to mean Genesis or Wii outside a system folder.
    public static let sharedExtensions: Set<String> = ["iso", "cue", "chd", "bin", "zip", "7z", "rvz", "m3u", "img", "ciso",
                                                       "md", "wad"]

    public static func named(_ key: String) -> GamePlatform? { all.first { $0.key == key } }

    /// Platform for a ROM file: its extension, or for shared types the nearest folder named after a system.
    /// nil means the file is not a ROM Mneme knows; `.some(nil)` means a ROM whose system must be chosen.
    public static func detect(_ file: URL) -> GamePlatform?? {
        let ext = file.pathExtension.lowercased()
        if let platform = all.first(where: { $0.extensions.contains(ext) }) { return .some(platform) }
        guard sharedExtensions.contains(ext) else { return nil }
        // The two nearest folders only: a home folder called "dc" or "gb" must not claim every zip below it.
        for folder in file.deletingLastPathComponent().pathComponents.reversed().prefix(2) {
            let name = folder.lowercased()
            if let platform = all.first(where: { $0.folders.contains(name) }) { return .some(platform) }
        }
        return .some(nil)
    }
}

extension GamePlatform {
    private static let streamPrefix = "stream:"
    /// The key for games streamed from a host, and the host's name in such a key (nil for any other key).
    public static func streamKey(host: String) -> String { streamPrefix + host }
    static func streamHost(_ key: String?) -> String? {
        guard let key, key.hasPrefix(streamPrefix) else { return nil }
        return String(key.dropFirst(streamPrefix.count))
    }

    /// Shown in tags and the sidebar: "Mac", a system name, or the streaming host's name.
    public static func displayName(_ key: String?) -> String {
        guard let key else { return "Mac" }
        return streamHost(key) ?? named(key)?.name ?? key
    }

    /// Mac apps and games streamed from a PC: the ones Steam may know.
    public static func isDesktop(_ key: String?) -> Bool { key == nil || streamHost(key) != nil }

    /// TheGamesDB platforms a game with this key may match. Mac apps and streamed PC games
    /// match Mac OS and PC listings; a ROM matches its system's listings.
    public static func catalogPlatforms(_ key: String?) -> Set<Int> {
        guard let key, streamHost(key) == nil else { return TitleMatcher.desktopPlatforms }
        return named(key)?.tgdb ?? []
    }
}

extension GamePlatform {
    /// SF Symbol for a platform key in the sidebar.
    public static func symbol(_ key: String?) -> String {
        key == nil ? "laptopcomputer" : streamHost(key) != nil ? "play.tv" : "gamecontroller"
    }
}
