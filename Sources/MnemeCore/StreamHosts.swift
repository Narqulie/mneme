import Darwin
import Foundation
import GRDB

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

extension Moonlight {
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

    static func enhancedHosts(_ sources: Sources) -> [StreamHost] {
        guard FileManager.default.fileExists(atPath: sources.enhancedStore.path) else { return [] }
        var config = Configuration()
        config.readonly = true
        guard let store = try? DatabaseQueue(path: sources.enhancedStore.path, configuration: config),
              let rows = try? store.read({ try Row.fetchAll($0, sql: "SELECT * FROM ZHOST WHERE ZUUID IS NOT NULL") })
        else { return [] }
        return rows.map { row in
            let uuid: String = row["ZUUID"]
            let name = [row["ZCUSTOMNAME"], row["ZNAME"]].compactMap { ($0 as String?) }.first { !$0.isEmpty } ?? uuid
            let addresses = ["ZLOCALADDRESS", "ZADDRESS"]
                .compactMap { row.hasColumn($0) ? row[$0] as String? : nil }.filter { !$0.isEmpty }
            return StreamHost(uuid: uuid, name: name, addresses: unique(addresses),
                              mac: row.hasColumn("ZMAC") ? parseMAC(row["ZMAC"] as DatabaseValue) : nil)
        }
    }

    static func qtHosts(_ sources: Sources) -> [StreamHost] {
        guard let data = try? Data(contentsOf: sources.qtPreferences),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [] }
        let count = (plist["hosts.size"] as? Int) ?? Int(plist["hosts.size"] as? String ?? "") ?? 0
        return stride(from: 1, through: count, by: 1).compactMap { h in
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

/// Is a host up, and waking it when it is not.
public enum HostPower {
    /// Sunshine answers `/serverinfo` on its HTTP port to anyone. An answer from another host
    /// (its `uniqueid` differs) does not count. Addresses are asked at the same time.
    public static func isOnline(_ host: StreamHost, timeout: TimeInterval = 2) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: Bool.self) { group in
            for address in host.addresses {
                group.addTask {
                    // A bare IPv6 address needs brackets; "name:port" or "[v6]:port" is used as it is.
                    let ipv6 = address.filter { $0 == ":" }.count > 1 && !address.hasPrefix("[")
                    let authority = ipv6 ? "[\(address)]" : address
                    let port = authority.contains("]:") || (!ipv6 && authority.contains(":")) ? "" : ":47989"
                    guard let url = URL(string: "http://\(authority)\(port)/serverinfo"),
                          let (data, response) = try? await session.data(from: url),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
                    let body = String(decoding: data, as: UTF8.self)
                    guard let start = body.range(of: "<uniqueid>"), let end = body.range(of: "</uniqueid>"),
                          start.upperBound <= end.lowerBound else { return true }
                    return body[start.upperBound..<end.lowerBound].caseInsensitiveCompare(host.uuid) == .orderedSame
                }
            }
            for await up in group where up { group.cancelAll(); return true }
            return false
        }
    }

    /// The Wake-on-LAN magic packet: six 0xFF bytes, then the MAC sixteen times.
    public static func magicPacket(_ mac: [UInt8]) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: mac, count: 16).joined())
    }

    /// Broadcasts the magic packet on the local network (UDP port 9). The host's network card must have
    /// Wake-on-LAN turned on; nothing confirms the wake except the host coming online.
    public static func wake(_ host: StreamHost) throws {
        guard let mac = host.mac else { throw WakeError.noMAC(host.name) }
        let packet = magicPacket(mac)
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { throw WakeError.socket(errno) }
        defer { close(socket) }
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(9).bigEndian
        address.sin_addr.s_addr = INADDR_BROADCAST
        let sent = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(socket, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == packet.count else { throw WakeError.socket(errno) }
    }

    public enum WakeError: LocalizedError, Equatable {
        case noMAC(String), socket(Int32)
        public var errorDescription: String? {
            switch self {
            case .noMAC(let name): "Moonlight has not recorded \(name)'s network address, so it cannot be woken from here."
            case .socket(let code): "Could not send the wake signal (\(String(cString: strerror(code))))."
            }
        }
    }
}
