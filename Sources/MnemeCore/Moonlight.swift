import Foundation

/// A game a Sunshine host serves, as Moonlight knows it.
public struct StreamGame: Sendable, Equatable {
    public let hostID: String      // Moonlight's host UUID
    public let hostName: String
    public let appID: Int
    public let name: String
    public let boxart: URL?        // Moonlight's cached box art, when it has fetched it

    public var address: StreamAddress { StreamAddress(host: hostID, hostName: hostName, app: name) }
}

/// The library path of a streamed game: `moonlight://<host uuid>/<app name>?host=<host name>`.
/// It carries everything `Moonlight stream <host> <app>` needs, so a title edit cannot break launching.
public struct StreamAddress: Equatable, Sendable {
    public let host: String
    public let hostName: String
    public let app: String

    public init(host: String, hostName: String, app: String) {
        self.host = host; self.hostName = hostName; self.app = app
    }

    public init?(_ path: String) {
        guard let parts = URLComponents(string: path), parts.scheme == "moonlight", let host = parts.host,
              parts.path.count > 1 else { return nil }
        self.host = host
        self.app = String(parts.path.dropFirst())
        self.hostName = parts.queryItems?.first { $0.name == "host" }?.value ?? host
    }

    public var path: String {
        var parts = URLComponents()
        parts.scheme = "moonlight"
        parts.host = host
        parts.path = "/" + app
        parts.queryItems = [URLQueryItem(name: "host", value: hostName)]
        return parts.string!
    }

    /// Platform key for games from this host; the sidebar and tags show the host name.
    public var platform: String { "stream:\(hostName)" }
}

/// Reads the hosts and games Moonlight (moonlight-qt) has paired and cached. Nothing is sent to the hosts:
/// Moonlight refreshes this list whenever it connects.
public enum Moonlight {
    public static var preferences: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.moonlight-stream.Moonlight.plist")
    }

    public static var boxartCache: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Moonlight Game Streaming Project/Moonlight/boxart")
    }

    /// Qt stores arrays flat: `hosts.size`, `hosts.1.hostname`, `hosts.1.apps.2.name`, counting from 1.
    public static func games(preferences: URL = preferences, boxart: URL = boxartCache) -> [StreamGame] {
        guard let data = try? Data(contentsOf: preferences),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [] }
        func int(_ key: String) -> Int { (plist[key] as? Int) ?? Int(plist[key] as? String ?? "") ?? 0 }
        var games: [StreamGame] = []
        for h in stride(from: 1, through: int("hosts.size"), by: 1) {
            guard let hostID = plist["hosts.\(h).uuid"] as? String else { continue }
            let hostName = (plist["hosts.\(h).hostname"] as? String) ?? hostID
            for a in stride(from: 1, through: int("hosts.\(h).apps.size"), by: 1) {
                let key = "hosts.\(h).apps.\(a)"
                guard let name = plist["\(key).name"] as? String, (plist["\(key).hidden"] as? Bool) != true else { continue }
                let appID = int("\(key).id")
                let art = boxart.appendingPathComponent(hostID).appendingPathComponent("\(appID).png")
                games.append(StreamGame(hostID: hostID, hostName: hostName, appID: appID, name: name,
                                        boxart: FileManager.default.fileExists(atPath: art.path) ? art : nil))
            }
        }
        return games
    }
}
