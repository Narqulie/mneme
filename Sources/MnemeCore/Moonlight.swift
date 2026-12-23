import Foundation

/// A game a Sunshine host serves, as Moonlight knows it.
public struct StreamGame: Sendable, Equatable {
    public let hostID: String      // the host's UUID, the same in every Moonlight install
    public let hostName: String
    public let name: String
    public let boxart: URL?        // the client's cached box art, when it has fetched it

    public init(hostID: String, hostName: String, name: String, boxart: URL?) {
        self.hostID = hostID; self.hostName = hostName; self.name = name; self.boxart = boxart
    }

    public var address: StreamAddress { StreamAddress(host: hostID, hostName: hostName, app: name) }
}

/// A Sunshine host as Moonlight knows it: where to reach it and how to wake it.
public struct StreamHost: Sendable, Equatable, Identifiable {
    public let uuid: String
    public let name: String
    public let addresses: [String]   // the local address, then one entered by hand (a VPN address, say)
    public let mac: [UInt8]?         // for Wake-on-LAN, when the client has recorded it
    public var id: String { uuid }
    /// The platform key of this host's games.
    public var platform: String { GamePlatform.streamKey(host: name) }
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
    public var platform: String { GamePlatform.streamKey(host: hostName) }
}

/// Reads the hosts and games Moonlight (moonlight-qt) has paired and cached. Nothing is sent to the hosts;
/// Moonlight refreshes its list whenever it connects.
public enum Moonlight {
    public static let bundleID = "com.moonlight-stream.Moonlight"

    public struct Sources: Sendable {
        public var preferences: URL
        public var boxart: URL

        public static var user: Sources {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Sources(
                preferences: home.appendingPathComponent("Library/Preferences/com.moonlight-stream.Moonlight.plist"),
                boxart: home.appendingPathComponent("Library/Caches/Moonlight Game Streaming Project/Moonlight/boxart"))
        }
    }

    public static func games(from sources: Sources = .user) -> [StreamGame] {
        var seen = Set<String>()
        return qtGames(sources).filter { seen.insert("\($0.hostID.lowercased())/\($0.name.lowercased())").inserted }
    }

    public static func hosts(from sources: Sources = .user) -> [StreamHost] { qtHosts(sources) }

    // MARK: Preferences (flat arrays in its preferences: hosts.size, hosts.1.hostname, hosts.1.apps.2.name, from 1)

    private static func qtPlist(_ sources: Sources) -> [String: Any] {
        guard let data = try? Data(contentsOf: sources.preferences),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [:] }
        return plist
    }

    private static func int(_ plist: [String: Any], _ key: String) -> Int {
        (plist[key] as? Int) ?? Int(plist[key] as? String ?? "") ?? 0
    }

    static func qtGames(_ sources: Sources) -> [StreamGame] {
        let plist = qtPlist(sources)
        var games: [StreamGame] = []
        for h in stride(from: 1, through: int(plist, "hosts.size"), by: 1) {
            guard let hostID = plist["hosts.\(h).uuid"] as? String else { continue }
            let hostName = (plist["hosts.\(h).hostname"] as? String) ?? hostID
            for a in stride(from: 1, through: int(plist, "hosts.\(h).apps.size"), by: 1) {
                let key = "hosts.\(h).apps.\(a)"
                guard let name = plist["\(key).name"] as? String, (plist["\(key).hidden"] as? Bool) != true else { continue }
                let art = sources.boxart.appendingPathComponent(hostID).appendingPathComponent("\(int(plist, "\(key).id")).png")
                games.append(StreamGame(hostID: hostID, hostName: hostName, name: name,
                                        boxart: FileManager.default.fileExists(atPath: art.path) ? art : nil))
            }
        }
        return games
    }

    static func qtHosts(_ sources: Sources) -> [StreamHost] {
        let plist = qtPlist(sources)
        return stride(from: 1, through: int(plist, "hosts.size"), by: 1).compactMap { h in
            guard let uuid = plist["hosts.\(h).uuid"] as? String else { return nil }
            // Not the remote address: on another network it is somebody else's router.
            let addresses = ["localaddress", "manualaddress"]
                .compactMap { plist["hosts.\(h).\($0)"] as? String }.filter { !$0.isEmpty }
            let mac = (plist["hosts.\(h).mac"] as? Data).map { [UInt8]($0) }
            return StreamHost(uuid: uuid, name: (plist["hosts.\(h).hostname"] as? String) ?? uuid, addresses: unique(addresses),
                              mac: mac?.count == 6 && mac != [0, 0, 0, 0, 0, 0] ? mac : nil)
        }
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}
