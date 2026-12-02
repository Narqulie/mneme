import Foundation

/// A game installed through the Steam client on this Mac.
public struct InstalledSteamGame: Sendable, Equatable {
    public let appID: Int
    public let name: String
    public let folder: URL   // steamapps/common/<installdir>
    /// How Mneme stores and starts it: Steam starts the game, with its overlay and cloud saves.
    public var path: String { "steam://rungameid/\(appID)" }
}

/// Reads the Steam client's library folders and app manifests (Valve KeyValues text files).
public enum SteamLibrary {
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Steam")
    }

    /// Steam's own runtimes and tools, which are listed like games.
    static let notGames: Set<Int> = [228980, 1070560, 1391110, 1628350, 1493710]

    /// Fully installed games in every library folder, by name. Empty when Steam is not installed.
    public static func installed(root: URL = defaultRoot) -> [InstalledSteamGame] {
        var libraries = [root]
        if let text = try? String(contentsOf: root.appendingPathComponent("steamapps/libraryfolders.vdf"), encoding: .utf8),
           let folders = parse(text)["libraryfolders"]?.dictionary {
            libraries += folders.values.compactMap { $0.dictionary?["path"]?.string }.map { URL(fileURLWithPath: $0) }
        }
        var seen = Set<Int>()
        var games: [InstalledSteamGame] = []
        for library in libraries {
            let apps = library.appendingPathComponent("steamapps")
            let files = (try? FileManager.default.contentsOfDirectory(atPath: apps.path)) ?? []
            for file in files where file.hasPrefix("appmanifest_") && file.hasSuffix(".acf") {
                guard let text = try? String(contentsOf: apps.appendingPathComponent(file), encoding: .utf8),
                      let state = parse(text)["AppState"]?.dictionary,
                      let id = state["appid"]?.string.flatMap(Int.init), !notGames.contains(id),
                      let name = state["name"]?.string, let folder = state["installdir"]?.string,
                      // StateFlags bit 4: fully installed (not downloading or waiting to update).
                      let flags = state["StateFlags"]?.string.flatMap(Int.init), flags & 4 != 0,
                      seen.insert(id).inserted
                else { continue }
                games.append(InstalledSteamGame(appID: id, name: name,
                                                 folder: apps.appendingPathComponent("common/\(folder)")))
            }
        }
        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The app id of a stored Steam path.
    public static func appID(_ path: String) -> Int? {
        path.hasPrefix("steam://rungameid/") ? Int(path.dropFirst("steam://rungameid/".count)) : nil
    }

    // MARK: KeyValues

    enum Value: Equatable {
        case string(String)
        case dictionary([String: Value])
        var string: String? { if case .string(let s) = self { s } else { nil } }
        var dictionary: [String: Value]? { if case .dictionary(let d) = self { d } else { nil } }
    }

    /// `"key" "value"` pairs and `"key" { … }` blocks. Keys repeat rarely; the last one wins.
    static func parse(_ text: String) -> [String: Value] {
        var tokens: [String?] = []   // nil = "{", "}" is a closing marker
        var closing = Set<Int>()
        var chars = text.makeIterator()
        while let c = chars.next() {
            switch c {
            case "\"":
                var word = ""
                while let n = chars.next(), n != "\"" {
                    if n == "\\", let escaped = chars.next() { word.append(escaped) } else { word.append(n) }
                }
                tokens.append(word)
            case "{": tokens.append(nil)
            case "}": closing.insert(tokens.count); tokens.append(nil)
            default: continue
            }
        }
        var index = 0
        func block() -> [String: Value] {
            var out: [String: Value] = [:]
            while index < tokens.count {
                if closing.contains(index) { index += 1; return out }
                guard let key = tokens[index] else { index += 1; continue }
                index += 1
                guard index < tokens.count else { break }
                if let value = tokens[index] {
                    out[key] = .string(value)
                    index += 1
                } else if !closing.contains(index) {
                    index += 1
                    out[key] = .dictionary(block())
                }
            }
            return out
        }
        return block()
    }
}
