import AppKit
import GRDB
import MnemeCore
import SwiftUI
import UniformTypeIdentifiers

/// What the interface shows for one game, from library.db.
struct GameItem: Identifiable, Hashable, Sendable {
    var entryID: Int64
    var id: Int64 { entryID }
    var matched: Bool
    var edited: Bool
    var favourite: Bool
    var status: GameStatus?
    var statusDate: Date?
    var customArt: Bool
    var lastPlayed: Date?
    var playTime: TimeInterval
    var weekTime: TimeInterval
    var title: String
    var year: Int?
    var genres: [String]
    var summary: String
    var path: String
    var kind: EntryKind
    var platform: String?       // nil for Mac apps; see GamePlatform
    var developer: String?
    var coverURL: URL?
    var heroURL: URL?
    var hue: Double
    /// The app or file is not at its path (moved to another disk, deleted, or the disk is unplugged), or the
    /// launcher no longer lists the game as installed.
    var missing: Bool

    var colors: [Color] {
        [Color(hue: hue, saturation: 0.75, brightness: 0.95),
         Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.45)]
    }

    /// Stable across launches (String.hashValue is randomised per run).
    static func hue(for title: String) -> Double {
        Double(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
    }

    /// `art` maps a cached image's sha256 to its file, and `installed` holds the paths Steam and Heroic list;
    /// both are read once per library update.
    init(entry: LibraryEntry, art: [String: URL], installed: Set<String>) {
        entryID = entry.id
        matched = entry.isMatched
        edited = entry.edited
        favourite = entry.favourite
        status = entry.status
        statusDate = entry.statusAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        customArt = entry.customArt
        lastPlayed = entry.lastPlayed.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        playTime = TimeInterval(entry.playSeconds)
        weekTime = TimeInterval(entry.weekSeconds)
        title = entry.title
        summary = entry.summary ?? ""
        year = entry.year
        genres = entry.genres?.components(separatedBy: ", ").filter { !$0.isEmpty } ?? []
        developer = entry.developer
        path = entry.path
        kind = entry.kind
        platform = entry.platform
        missing = switch entry.kind {
        case .app, .executable, .rom: !FileManager.default.fileExists(atPath: entry.path)
        case .steam, .heroic: !installed.contains(entry.path)
        case .stream: false
        }
        coverURL = entry.coverSHA.flatMap { art[$0] } ?? entry.localCover.map { URL(fileURLWithPath: $0) }
        heroURL = entry.heroSHA.flatMap { art[$0] }
        hue = Self.hue(for: entry.title)
    }

    var platformName: String { GamePlatform.displayName(platform) }
    /// False for a ROM whose system is not chosen yet: it belongs to no platform, not to Mac.
    var placed: Bool { platform != nil || kind != .rom }
    /// A file on this Mac (not a stream or a Steam game), so Show in Finder applies.
    var isFile: Bool { kind.isFile }

    /// The cache names files `<sha256>.<ext>`; the extension is not stored, so list the folder.
    static func cachedArt() -> [String: URL] {
        let directory = MnemePaths.art
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Dictionary(names.map { (($0 as NSString).deletingPathExtension, directory.appendingPathComponent($0)) },
                          uniquingKeysWith: { first, _ in first })
    }

    static func installedByLaunchers() -> Set<String> {
        Set(SteamLibrary.installed().map(\.path) + HeroicLibrary.installed().map(\.path))
    }

    var missingHint: String {
        isFile ? "Not found at \(path). Move it back, connect its disk, or remove it."
               : "\(kind == .steam ? "Steam" : "Heroic") does not list it as installed. Install it there, connect its disk, or remove it."
    }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
