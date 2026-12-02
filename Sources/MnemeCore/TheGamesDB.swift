import Foundation

// MARK: Wire models (https://api.thegamesdb.net, v1)

public struct TGDBGame: Codable, Sendable, Equatable {
    public let id: Int
    public let gameTitle: String
    public let releaseDate: String?
    public let platform: Int
    public let overview: String?
    public let developers: [Int]?
    public let publishers: [Int]?
    public let genres: [Int]?

    enum CodingKeys: String, CodingKey {
        case id, platform, overview, developers, publishers, genres
        case gameTitle = "game_title", releaseDate = "release_date"
    }

    public init(id: Int, gameTitle: String, releaseDate: String? = nil, platform: Int, overview: String? = nil,
                developers: [Int]? = nil, publishers: [Int]? = nil, genres: [Int]? = nil) {
        self.id = id; self.gameTitle = gameTitle; self.releaseDate = releaseDate; self.platform = platform
        self.overview = overview; self.developers = developers
        self.publishers = publishers; self.genres = genres
    }
}

public struct TGDBImage: Decodable, Sendable, Equatable {
    public let id: Int
    public let type: String
    public let side: String?
    public let filename: String
    public init(id: Int, type: String, side: String? = nil, filename: String) {
        self.id = id; self.type = type; self.side = side; self.filename = filename
    }
}

public struct TGDBSearch: Sendable {
    public var games: [TGDBGame]
    public var imageBase: String                   // e.g. https://cdn.thegamesdb.net/images/large/
    public var boxart: [Int: [TGDBImage]]          // by game id
    public var platforms: [Int: String]            // TGDB platform id -> name
    public var remaining: Int?                     // monthly allowance left
    public init(games: [TGDBGame], imageBase: String, boxart: [Int: [TGDBImage]], platforms: [Int: String], remaining: Int? = nil) {
        self.games = games; self.imageBase = imageBase; self.boxart = boxart; self.platforms = platforms; self.remaining = remaining
    }
}

public struct TGDBImages: Sendable {
    public var imageBase: String
    public var images: [TGDBImage]
    public init(imageBase: String, images: [TGDBImage]) { self.imageBase = imageBase; self.images = images }
}

public struct TGDBReferences: Sendable {
    public var genres: [Int: String]
    public var developers: [Int: String]
    public var publishers: [Int: String]
    public init(genres: [Int: String], developers: [Int: String], publishers: [Int: String]) {
        self.genres = genres; self.developers = developers; self.publishers = publishers
    }
}

public enum TGDBError: Error, LocalizedError, Equatable {
    case noKey
    case http(Int)
    case quotaExhausted
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .noKey: "No TheGamesDB key. Add it in Mneme > Settings."
        case .http(let code): "TheGamesDB answered HTTP \(code)."
        // TheGamesDB answers 403 both for a wrong key and for a used-up allowance.
        case .quotaExhausted: "TheGamesDB refused the request. Check the key in Settings; if it is right, this month's allowance is used up."
        case .badResponse: "TheGamesDB sent a response Mneme could not read."
        }
    }
}

/// What the sync needs from TheGamesDB. The live client is `TGDBClient`; tests supply a stub.
public protocol TGDBService: Sendable {
    /// `platforms` limits the search to those TheGamesDB platform ids; nil searches every platform.
    func games(named name: String, platforms: Set<Int>?) async throws -> TGDBSearch
    func images(gameID: Int) async throws -> TGDBImages
    func references() async throws -> TGDBReferences
    func download(_ url: URL) async throws -> Data
}

public struct TGDBClient: TGDBService {
    private let key: String
    private let session: URLSession
    private static let base = "https://api.thegamesdb.net"

    /// The key travels in the query string, so the default session's disk cache must not keep the URLs.
    public init(key: String, session: URLSession = URLSession(configuration: .ephemeral)) { self.key = key; self.session = session }

    public func games(named name: String, platforms: Set<Int>?) async throws -> TGDBSearch {
        var query = ["name": name, "fields": "overview,genres,publishers", "include": "boxart,platform"]
        if let platforms, !platforms.isEmpty { query["filter[platform]"] = platforms.sorted().map(String.init).joined(separator: ",") }
        let json = try await get("/v1/Games/ByGameName", query)
        let games = ((json["data"] as? [String: Any])?["games"] as? [[String: Any]]) ?? []
        let include = json["include"] as? [String: Any]
        let boxartNode = include?["boxart"] as? [String: Any]
        let base = (boxartNode?["base_url"] as? [String: Any])?["large"] as? String ?? "https://cdn.thegamesdb.net/images/large/"
        var boxart: [Int: [TGDBImage]] = [:]
        for (id, list) in (boxartNode?["data"] as? [String: Any]) ?? [:] {
            if let gameID = Int(id) { boxart[gameID] = try decode([TGDBImage].self, list) }
        }
        var platforms: [Int: String] = [:]
        for (_, value) in (include?["platform"] as? [String: Any]) ?? [:] {
            if let platform = value as? [String: Any], let id = platform["id"] as? Int, let title = platform["name"] as? String {
                platforms[id] = title
            }
        }
        return TGDBSearch(games: try decode([TGDBGame].self, games), imageBase: base, boxart: boxart,
                          platforms: platforms, remaining: json["remaining_monthly_allowance"] as? Int)
    }

    public func images(gameID: Int) async throws -> TGDBImages {
        let json = try await get("/v1/Games/Images", ["games_id": String(gameID), "filter[type]": "fanart,screenshot"])
        let data = json["data"] as? [String: Any]
        let base = (data?["base_url"] as? [String: Any])?["large"] as? String ?? "https://cdn.thegamesdb.net/images/large/"
        let list = ((data?["images"] as? [String: Any])?[String(gameID)]) ?? []
        return TGDBImages(imageBase: base, images: try decode([TGDBImage].self, list))
    }

    public func references() async throws -> TGDBReferences {
        async let genres = names("/v1/Genres", "genres")
        async let developers = names("/v1/Developers", "developers")
        async let publishers = names("/v1/Publishers", "publishers")
        return try await TGDBReferences(genres: genres, developers: developers, publishers: publishers)
    }

    public func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw TGDBError.http(http.statusCode) }
        return data
    }

    // MARK: Private

    private func names(_ path: String, _ field: String) async throws -> [Int: String] {
        let json = try await get(path, [:])
        var out: [Int: String] = [:]
        for (_, value) in ((json["data"] as? [String: Any])?[field] as? [String: Any]) ?? [:] {
            if let row = value as? [String: Any], let id = row["id"] as? Int, let name = row["name"] as? String { out[id] = name }
        }
        return out
    }

    private func get(_ path: String, _ query: [String: String]) async throws -> [String: Any] {
        var parts = URLComponents(string: Self.base + path)!
        parts.queryItems = ([("apikey", key)] + query.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        let (data, response) = try await session.data(from: parts.url!)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 429 { throw TGDBError.quotaExhausted }
        guard status == 200 else { throw TGDBError.http(status) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TGDBError.badResponse }
        return json
    }

    private func decode<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }
}
