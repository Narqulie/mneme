import Darwin
import Foundation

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
