import Foundation
import GRDB

/// A game a Sunshine host serves, as a Moonlight client knows it.
public struct StreamGame: Sendable, Equatable {
    public let hostID: String      // the host's UUID, the same in every Moonlight client
    public let hostName: String
    public let appID: String
    public let name: String
    public let boxart: URL?        // the client's cached box art, when it has fetched it

    public init(hostID: String, hostName: String, appID: String, name: String, boxart: URL?) {
        self.hostID = hostID; self.hostName = hostName; self.appID = appID; self.name = name; self.boxart = boxart
    }

    public var address: StreamAddress { StreamAddress(host: hostID, hostName: hostName, app: name) }
}

/// The library path of a streamed game: `moonlight://<host uuid>/<app name>`. The host's name is not part
/// of it, so renaming the host in Moonlight does not add its games again.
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
        self.hostName = host
    }

    public var path: String {
        var parts = URLComponents()
        parts.scheme = "moonlight"
        parts.host = host
        parts.path = "/" + app
        return parts.string!
    }

    /// Platform key for games from this host; the sidebar and tags show the host name.
    public var platform: String { "stream:\(hostName)" }
}

/// Reads the hosts and games the Moonlight clients have paired and cached: Moonlight Enhanced
/// (std.skyhua.MoonlightMacEnhanced) and Moonlight (moonlight-qt). Nothing is sent to the hosts;
/// each client refreshes its list whenever it connects.
public enum Moonlight {
    public static let enhancedBundleID = "std.skyhua.MoonlightMacEnhanced"
    public static let qtBundleID = "com.moonlight-stream.Moonlight"

    public struct Sources: Sendable {
        public var qtPreferences: URL
        public var qtBoxart: URL
        public var enhancedStore: URL
        public var enhancedBoxart: URL

        public static var user: Sources {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Sources(
                qtPreferences: home.appendingPathComponent("Library/Preferences/com.moonlight-stream.Moonlight.plist"),
                qtBoxart: home.appendingPathComponent("Library/Caches/Moonlight Game Streaming Project/Moonlight/boxart"),
                enhancedStore: home.appendingPathComponent("Library/Application Support/Moonlight/Moonlight_macOS.sqlite"),
                enhancedBoxart: home.appendingPathComponent("Library/Caches/\(enhancedBundleID)"))
        }
    }

    /// Games from both clients, once per host and title. Moonlight Enhanced wins where both know a game.
    public static func games(from sources: Sources = .user) -> [StreamGame] {
        var seen = Set<String>()
        return (enhancedGames(sources) + qtGames(sources)).filter {
            seen.insert("\($0.hostID.lowercased())/\($0.name.lowercased())").inserted
        }
    }

    /// Moonlight Enhanced keeps hosts and apps in a Core Data store (ZHOST, ZAPP), box art in its cache folder.
    static func enhancedGames(_ sources: Sources) -> [StreamGame] {
        guard FileManager.default.fileExists(atPath: sources.enhancedStore.path) else { return [] }
        var config = Configuration()
        config.readonly = true
        guard let store = try? DatabaseQueue(path: sources.enhancedStore.path, configuration: config),
              let rows = try? store.read({ db in
                  try Row.fetchAll(db, sql: """
                      SELECT h.ZUUID AS host, COALESCE(NULLIF(h.ZCUSTOMNAME, ''), h.ZNAME) AS hostName,
                             a.ZID AS id, a.ZNAME AS name
                      FROM ZAPP a JOIN ZHOST h ON h.Z_PK = a.ZHOST
                      WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND h.ZUUID IS NOT NULL AND a.ZNAME IS NOT NULL
                      """)
              })
        else { return [] }
        return rows.map { row in
            let host: String = row["host"], id: String = row["id"] ?? ""
            let art = sources.enhancedBoxart.appendingPathComponent(host).appendingPathComponent("\(id).png")
            return StreamGame(hostID: host, hostName: row["hostName"] ?? host, appID: id, name: row["name"],
                              boxart: FileManager.default.fileExists(atPath: art.path) ? art : nil)
        }
    }

    /// moonlight-qt stores arrays flat in its preferences: `hosts.size`, `hosts.1.hostname`, `hosts.1.apps.2.name`,
    /// counting from 1.
    static func qtGames(_ sources: Sources) -> [StreamGame] {
        guard let data = try? Data(contentsOf: sources.qtPreferences),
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
                let appID = String(int("\(key).id"))
                let art = sources.qtBoxart.appendingPathComponent(hostID).appendingPathComponent("\(appID).png")
                games.append(StreamGame(hostID: hostID, hostName: hostName, appID: appID, name: name,
                                        boxart: FileManager.default.fileExists(atPath: art.path) ? art : nil))
            }
        }
        return games
    }
}
