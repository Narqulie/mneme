import Foundation

/// Something found by dropping a file or folder.
public struct Candidate: Sendable, Hashable {
    public let url: URL
    public let kind: EntryKind       // app, executable or rom
    public let title: String
    public var platform: String? = nil
}

public struct AddResult: Sendable, Equatable {
    public var added = 0
    public var skipped = 0   // already in the library
    public var ignored = 0   // not an app, executable or ROM
    public init(added: Int = 0, skipped: Int = 0, ignored: Int = 0) {
        self.added = added; self.skipped = skipped; self.ignored = ignored
    }
}

public enum GameScanner {
    /// Dropped `.app` bundles, executables and ROMs are taken as they are. A folder is scanned
    /// recursively for `.app` bundles and ROMs whose system is known; loose executables are skipped
    /// (that would sweep up every helper binary and script), and so are disc images and archives
    /// outside a folder named after a system.
    public static func candidates(in url: URL) -> [Candidate] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }

        if url.pathExtension == "app" && isDirectory.boolValue {
            return [Candidate(url: url, kind: .app, title: appTitle(url))]
        }
        if !isDirectory.boolValue {
            if let platform = GamePlatform.detect(url) { return [rom(url, platform)] }
            guard FileManager.default.isExecutableFile(atPath: url.path) else { return [] }
            return [Candidate(url: url, kind: .executable, title: url.deletingPathExtension().lastPathComponent)]
        }
        let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: nil,
            options: [.skipsPackageDescendants, .skipsHiddenFiles])
        var found: [Candidate] = []
        while let item = walker?.nextObject() as? URL {
            if item.pathExtension == "app" {
                found.append(Candidate(url: item, kind: .app, title: appTitle(item)))
            } else if case .some(.some(let platform)) = GamePlatform.detect(item), !isDiscTrack(item) {
                found.append(rom(item, platform))
            }
        }
        let discs = Set(found.filter { $0.url.pathExtension.lowercased() == "m3u" }.flatMap { listedDiscs($0.url) })
        return discs.isEmpty ? found : found.filter { !discs.contains($0.url.standardizedFileURL.path) }
    }

    /// The disc images an .m3u playlist names, one per line, relative to the playlist. The playlist is the game.
    static func listedDiscs(_ playlist: URL) -> [String] {
        guard let text = try? String(contentsOf: playlist, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { URL(fileURLWithPath: $0, relativeTo: playlist.deletingLastPathComponent()).standardizedFileURL.path }
    }

    /// A .bin or .img next to a .cue or .gdi is one track of that disc, not a game of its own.
    static func isDiscTrack(_ file: URL) -> Bool {
        guard ["bin", "img"].contains(file.pathExtension.lowercased()) else { return false }
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []
        return siblings.contains { ["cue", "gdi"].contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// "Super Mario World (USA) [!].sfc" is shown as "Super Mario World" until a catalog match names it.
    static func rom(_ file: URL, _ platform: GamePlatform?) -> Candidate {
        let name = file.deletingPathExtension().lastPathComponent
        let title = name.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return Candidate(url: file, kind: .rom, title: title.isEmpty ? name : title, platform: platform?.key)
    }

    static func appTitle(_ app: URL) -> String {
        let info = Bundle(url: app)?.infoDictionary
        let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
        return name ?? app.deletingPathExtension().lastPathComponent
    }
}
