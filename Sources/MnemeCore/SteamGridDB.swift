import Foundation

/// SteamGridDB (steamgriddb.com): community covers and hero banners, for a person to pick from.
/// Needs a free API key from the user's SteamGridDB profile; nothing here runs automatically.
public struct SGDBGame: Sendable, Identifiable, Hashable {
    public let id: Int
    public let name: String
    public let year: Int?
}

public struct SGDBImage: Sendable, Identifiable, Hashable {
    public let id: Int
    public let url: URL
    public let thumb: URL
}

public enum ArtKind: String, Sendable, CaseIterable {
    case cover, hero
    public var name: String { self == .cover ? "Cover" : "Hero" }
}

public enum SGDBError: LocalizedError {
    case http(Int), badResponse
    public var errorDescription: String? {
        switch self {
        case .http(401), .http(403): "SteamGridDB refused the key. Check it in Settings."
        case .http(let code): "SteamGridDB answered \(code)."
        case .badResponse: "SteamGridDB sent something unexpected."
        }
    }
}

public struct SteamGridDBClient: Sendable {
    let key: String
    let session: URLSession
    static let base = URL(string: "https://www.steamgriddb.com/api/v2")!

    public init(key: String, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.key = key; self.session = session
    }

    public func search(_ term: String) async throws -> [SGDBGame] {
        let escaped = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? term
        return try await get("search/autocomplete/\(escaped)").compactMap { item in
            guard let id = item["id"] as? Int, let name = item["name"] as? String else { return nil }
            let year = (item["release_date"] as? Double).map { Calendar.current.component(.year, from: Date(timeIntervalSince1970: $0)) }
            return SGDBGame(id: id, name: name, year: year)
        }
    }

    /// Portrait covers (600x900) or hero banners for a game.
    public func images(_ kind: ArtKind, gameID: Int) async throws -> [SGDBImage] {
        let path = kind == .cover ? "grids/game/\(gameID)?dimensions=600x900,660x930" : "heroes/game/\(gameID)"
        return try await get(path).compactMap { item in
            guard let id = item["id"] as? Int, let url = (item["url"] as? String).flatMap(URL.init(string:)) else { return nil }
            return SGDBImage(id: id, url: url, thumb: (item["thumb"] as? String).flatMap(URL.init(string:)) ?? url)
        }
    }

    public func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SGDBError.http((response as? HTTPURLResponse)?.statusCode ?? 0) }
        return data
    }

    private func get(_ path: String) async throws -> [[String: Any]] {
        guard let url = URL(string: path, relativeTo: Self.base.appendingPathComponent("/")) else { throw SGDBError.badResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw SGDBError.http(code) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else { throw SGDBError.badResponse }
        return items
    }
}
