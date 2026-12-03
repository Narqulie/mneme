import Foundation
import GRDB

/// A game a Sunshine host serves, as a Moonlight client knows it.
public struct StreamGame: Sendable, Equatable {
    public let hostID: String      // the host's UUID, the same in every Moonlight client
    public let hostName: String
    public let name: String
    public let boxart: URL?        // the client's cached box art, when it has fetched it

    public init(hostID: String, hostName: String, name: String, boxart: URL?) {
        self.hostID = hostID; self.hostName = hostName; self.name = name; self.boxart = boxart
    }

    public var address: StreamAddress { StreamAddress(host: hostID, hostName: hostName, app: name) }
}

/// A Sunshine host as the Moonlight clients know it: where to reach it and how to wake it.
public struct StreamHost: Sendable, Equatable, Identifiable {
    public let uuid: String
    public let name: String
    public let addresses: [String]   // the local address, then one entered by hand (a VPN address, say)
    public let mac: [UInt8]?         // for Wake-on-LAN, when the client has recorded it
    public var id: String { uuid }
    /// The platform key of this host's games.
    public var platform: String { "stream:\(name)" }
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
    /// The host name comes from `hosts`, so a PC the two clients name differently is still one platform.
    public static func games(from sources: Sources = .user) -> [StreamGame] {
        let names = Dictionary(hosts(from: sources).map { ($0.uuid.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return (enhancedGames(sources) + qtGames(sources)).compactMap { game in
            guard seen.insert("\(game.hostID.lowercased())/\(game.name.lowercased())").inserted else { return nil }
            return StreamGame(hostID: game.hostID, hostName: names[game.hostID.lowercased()] ?? game.hostName,
                              name: game.name, boxart: game.boxart)
        }
    }

    /// Hosts from both clients, once per UUID, Moonlight Enhanced's name first; addresses are merged.
    public static func hosts(from sources: Sources = .user) -> [StreamHost] {
        var merged: [String: StreamHost] = [:]
        var order: [String] = []
        for host in enhancedHosts(sources) + qtHosts(sources) {
            let key = host.uuid.lowercased()
            if let known = merged[key] {
                merged[key] = StreamHost(uuid: known.uuid, name: known.name,
                                         addresses: known.addresses + host.addresses.filter { !known.addresses.contains($0) },
                                         mac: known.mac ?? host.mac)
            } else {
                merged[key] = host
                order.append(key)
            }
        }
        return order.compactMap { merged[$0] }
    }

    // MARK: Moonlight Enhanced (Core Data store: ZHOST, ZAPP; box art in its cache folder)

    private static func enhancedRows(_ sources: Sources, _ sql: String) -> [Row] {
        guard FileManager.default.fileExists(atPath: sources.enhancedStore.path) else { return [] }
        var config = Configuration()
        config.readonly = true
        guard let store = try? DatabaseQueue(path: sources.enhancedStore.path, configuration: config) else { return [] }
        return (try? store.read { try Row.fetchAll($0, sql: sql) }) ?? []
    }

    static func enhancedGames(_ sources: Sources) -> [StreamGame] {
        enhancedRows(sources, """
            SELECT h.ZUUID AS host, COALESCE(NULLIF(h.ZCUSTOMNAME, ''), h.ZNAME) AS hostName,
                   a.ZID AS id, a.ZNAME AS name
            FROM ZAPP a JOIN ZHOST h ON h.Z_PK = a.ZHOST
            WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND h.ZUUID IS NOT NULL AND a.ZNAME IS NOT NULL
            """).map { row in
            let host: String = row["host"], id: String = row["id"] ?? ""
            let art = sources.enhancedBoxart.appendingPathComponent(host).appendingPathComponent("\(id).png")
            return StreamGame(hostID: host, hostName: row["hostName"] ?? host, name: row["name"],
                              boxart: FileManager.default.fileExists(atPath: art.path) ? art : nil)
        }
    }

    static func enhancedHosts(_ sources: Sources) -> [StreamHost] {
        enhancedRows(sources, "SELECT * FROM ZHOST WHERE ZUUID IS NOT NULL").map { row in
            let uuid: String = row["ZUUID"]
            let name = [row["ZCUSTOMNAME"], row["ZNAME"]].compactMap { ($0 as String?) }.first { !$0.isEmpty } ?? uuid
            let addresses = ["ZLOCALADDRESS", "ZADDRESS"]
                .compactMap { row.hasColumn($0) ? row[$0] as String? : nil }.filter { !$0.isEmpty }
            return StreamHost(uuid: uuid, name: name, addresses: unique(addresses),
                              mac: row.hasColumn("ZMAC") ? parseMAC(row["ZMAC"] as DatabaseValue) : nil)
        }
    }

    // MARK: moonlight-qt (flat arrays in its preferences: hosts.size, hosts.1.hostname, hosts.1.apps.2.name, from 1)

    private static func qtPlist(_ sources: Sources) -> [String: Any] {
        guard let data = try? Data(contentsOf: sources.qtPreferences),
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
                let art = sources.qtBoxart.appendingPathComponent(hostID).appendingPathComponent("\(int(plist, "\(key).id")).png")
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

    /// Core Data may keep the MAC as text ("aa:bb:…") or as 6 bytes.
    static func parseMAC(_ value: DatabaseValue) -> [UInt8]? {
        if let bytes = Data.fromDatabaseValue(value), bytes.count == 6 { return [UInt8](bytes) }
        guard let text = String.fromDatabaseValue(value) else { return nil }
        let parts = text.split(whereSeparator: { ":-".contains($0) }).compactMap { UInt8($0, radix: 16) }
        return parts.count == 6 && parts != [0, 0, 0, 0, 0, 0] ? parts : nil
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}
