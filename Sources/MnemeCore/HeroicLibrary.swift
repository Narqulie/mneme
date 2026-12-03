import Foundation

/// A GOG or Epic game installed through Heroic Games Launcher.
public struct InstalledHeroicGame: Sendable, Equatable {
    public let runner: String     // gog | legendary (Epic)
    public let appName: String
    public let title: String
    public let folder: URL
    /// How Mneme stores and starts it: Heroic's own launch link.
    public var path: String { "heroic://launch/\(runner)/\(appName)" }
}

/// Reads Heroic's installed lists: `gog_store/installed.json` (titles from `store_cache/gog_library.json`)
/// and Legendary's `legendaryConfig/legendary/installed.json` for Epic. DLC is left out.
public enum HeroicLibrary {
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/heroic")
    }

    public static func installed(root: URL = defaultRoot) -> [InstalledHeroicGame] {
        (gog(root) + epic(root)).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func json(_ url: URL) -> Any? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    static func gog(_ root: URL) -> [InstalledHeroicGame] {
        guard let installed = (json(root.appendingPathComponent("gog_store/installed.json")) as? [String: Any])?["installed"]
                as? [[String: Any]] else { return [] }
        let library = (json(root.appendingPathComponent("store_cache/gog_library.json")) as? [String: Any])?["games"] as? [[String: Any]] ?? []
        let titles = Dictionary(library.compactMap { game -> (String, String)? in
            guard let id = game["app_name"] as? String, let title = game["title"] as? String else { return nil }
            return (id, title)
        }, uniquingKeysWith: { first, _ in first })
        return installed.compactMap { game in
            guard let id = game["appName"] as? String, let path = game["install_path"] as? String,
                  (game["is_dlc"] as? Bool) != true else { return nil }
            let folder = URL(fileURLWithPath: path)
            return InstalledHeroicGame(runner: "gog", appName: id, title: titles[id] ?? folder.deletingPathExtension().lastPathComponent, folder: folder)
        }
    }

    static func epic(_ root: URL) -> [InstalledHeroicGame] {
        guard let installed = json(root.appendingPathComponent("legendaryConfig/legendary/installed.json")) as? [String: [String: Any]]
        else { return [] }
        return installed.compactMap { key, game in
            guard (game["is_dlc"] as? Bool) != true, let path = game["install_path"] as? String else { return nil }
            let id = game["app_name"] as? String ?? key
            return InstalledHeroicGame(runner: "legendary", appName: id, title: game["title"] as? String ?? id,
                                       folder: URL(fileURLWithPath: path))
        }
    }
}
