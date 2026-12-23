import Foundation

/// One hit from Steam's store search.
public struct SteamHit: Sendable, Equatable, Codable {
    public let id: Int
    public let name: String
    public let image: URL?        // the small capsule image the search returns
    public init(id: Int, name: String, image: URL? = nil) { self.id = id; self.name = name; self.image = image }
}

/// A Steam store listing, as much of it as Mneme keeps.
public struct SteamGame: Sendable, Equatable {
    public let id: Int
    public let name: String
    public let summary: String?
    public let released: Int64?    // unix seconds
    public let genres: [String]
    public let developers: [String]
    public let header: URL?        // the store header, exact URL from the listing
    public let capsule: URL?       // the portrait library capsule, exact URL (hashed path, for listings with no classic cover)

    public init(id: Int, name: String, summary: String? = nil, released: Int64? = nil, genres: [String] = [],
                developers: [String] = [], header: URL? = nil, capsule: URL? = nil) {
        self.id = id; self.name = name; self.summary = summary; self.released = released; self.genres = genres
        self.developers = developers; self.header = header; self.capsule = capsule
    }

    /// Library art at its classic CDN path. Newer listings keep some assets under hashed paths, so either
    /// may be missing; a failed download is skipped and `capsule` / `header` stand in.
    var cover: URL { Self.asset(id, "library_600x900.jpg") }
    var hero: URL { Self.asset(id, "library_hero.jpg") }

    private static func asset(_ id: Int, _ file: String) -> URL {
        URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/\(file)")!
    }
}

/// What the sync needs from the Steam store. The live client is `SteamClient`; tests supply a stub.
public protocol SteamService: Sendable {
    func search(_ term: String) async throws -> [SteamHit]
    func details(appID: Int) async throws -> SteamGame?
    func download(_ url: URL) async throws -> Data
}

extension SteamService {
    /// The listing whose title matches exactly after normalising, else one matching the title without an edition
    /// suffix ("Pathfinder: Wrath of the Righteous - Enhanced Edition"). The name in the details must match too,
    /// so a DLC or a reused id is never taken. Anything less is not a match.
    func exactMatch(for title: String, in hits: [SteamHit]) async throws -> SteamGame? {
        let full = TitleMatcher.normalize(title)
        guard !full.isEmpty else { return nil }
        let base = TitleMatcher.baseTitle(title).map(TitleMatcher.normalize)
        let wanted = Set([full, base].compactMap { $0 })
        let ordered = hits.filter { TitleMatcher.normalize($0.name) == full }
            + hits.filter { base != nil && TitleMatcher.normalize($0.name) == base }
        for hit in ordered {
            if let game = try await details(appID: hit.id), wanted.contains(TitleMatcher.normalize(game.name)) { return game }
        }
        return nil
    }
}

/// Steam's public store endpoints: no key, about 200 requests per 5 minutes.
public struct SteamClient: SteamService {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ term: String) async throws -> [SteamHit] {
        var parts = URLComponents(string: "https://store.steampowered.com/api/storesearch/")!
        parts.queryItems = [.init(name: "term", value: term), .init(name: "cc", value: "us"), .init(name: "l", value: "english")]
        let json = try await object(parts.url!)
        return ((json["items"] as? [[String: Any]]) ?? []).compactMap { item in
            // Packages and bundles share the id space with apps; only apps can be looked up.
            guard (item["type"] as? String ?? "app") == "app",
                  let id = item["id"] as? Int, let name = item["name"] as? String else { return nil }
            return SteamHit(id: id, name: name, image: (item["tiny_image"] as? String).flatMap(URL.init(string:)))
        }
    }

    /// nil for listings that are not a game or an application (DLC, soundtracks, videos).
    public func details(appID: Int) async throws -> SteamGame? {
        let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appID)&l=english&cc=us")!
        guard let entry = try await object(url)["\(appID)"] as? [String: Any], entry["success"] as? Bool == true,
              let data = entry["data"] as? [String: Any], ["game", "application"].contains(data["type"] as? String),
              let name = data["name"] as? String
        else { return nil }
        let names = { (key: String) in ((data[key] as? [[String: Any]]) ?? []).compactMap { $0["description"] as? String } }
        return SteamGame(
            id: appID, name: name,
            summary: Self.plainText(data["short_description"] as? String),
            released: Self.parseDate((data["release_date"] as? [String: Any])?["date"] as? String),
            genres: names("genres"),
            developers: data["developers"] as? [String] ?? [],
            header: (data["header_image"] as? String).flatMap(URL.init(string:)),
            capsule: await libraryCapsule(appID: appID))
    }

    /// New listings (Moldwasher, 2026) have no `library_600x900.jpg`; the store API lists the portrait
    /// capsule under a hashed path. Best effort: nil when the call fails or the listing has none.
    private func libraryCapsule(appID: Int) async -> URL? {
        let input = #"{"ids":[{"appid":\#(appID)}],"context":{"country_code":"US"},"data_request":{"include_assets":true}}"#
        var parts = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1")!
        parts.queryItems = [.init(name: "input_json", value: input)]
        guard let url = parts.url, let json = try? await object(url),
              let items = (json["response"] as? [String: Any])?["store_items"] as? [[String: Any]],
              let assets = items.first?["assets"] as? [String: Any],
              let format = assets["asset_url_format"] as? String, let file = assets["library_capsule"] as? String
        else { return nil }
        let path = format.replacingOccurrences(of: "${FILENAME}", with: file).components(separatedBy: "?")[0]
        return URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/\(path)")
    }

    public func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw SteamError.http(http.statusCode) }
        return data
    }

    private func object(_ url: URL) async throws -> [String: Any] {
        let data = try await download(url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SteamError.badResponse }
        return json
    }

    /// Steam dates are "Oct 12, 2023" (sometimes "12 Oct, 2023" or "Oct 2023").
    static func parseDate(_ text: String?) -> Int64? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["MMM d, yyyy", "d MMM, yyyy", "MMM yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return Int64(date.timeIntervalSince1970) }
        }
        return nil
    }

    /// Short descriptions carry HTML entities and the odd tag.
    static func plainText(_ html: String?) -> String? {
        guard var text = html else { return nil }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

public enum SteamError: LocalizedError, Equatable {
    case http(Int), badResponse
    public var errorDescription: String? {
        switch self {
        case .http(429): "The Steam store is busy. Try again in a few minutes."
        case .http(let code): "The Steam store answered \(code)."
        case .badResponse: "The Steam store sent something unexpected, or the listing is gone."
        }
    }
}
