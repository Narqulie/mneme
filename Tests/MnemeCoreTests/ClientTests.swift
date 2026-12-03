import Foundation
import Testing
@testable import MnemeCore

/// Answers requests from a table instead of the network: path (with query) -> status and body.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: (Int, Data)] = [:]
    nonisolated(unsafe) static var seenHeaders: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let key = url.path + (url.query.map { "?" + $0 } ?? "")
        Self.seenHeaders = request.allHTTPHeaderFields ?? [:]
        let (status, body) = Self.answers[key] ?? Self.answers[url.path] ?? (404, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// Real response shapes (trimmed from live answers, 2026-12-03), so a change on their side shows up here first.
@Suite(.serialized) struct ClientTests {
    static let steamSearch = #"""
    {"total": 4, "items": [{"type": "app", "name": "Hades II", "id": 1145350, "tiny_image": "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/1145350/10c9138570a8d7ac9144f601ab0f2ccbc820337e/capsule_231x87.jpg?t=1779901265"}, {"type": "app", "name": "Hades", "id": 1145360, "tiny_image": "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/1145360/capsule_231x87.jpg?t=1758127023"}, {"type": "app", "name": "Hades' Star", "id": 755800, "tiny_image": "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/755800/capsule_231x87.jpg?t=1760538814"}, {"type": "app", "name": "Hades II Original Soundtrack", "id": 2950840, "tiny_image": "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/2950840/2929a094502c3eb005e2c6793e1ede1ce7c3b67d/capsule_231x87.jpg?t=1758829232"}]}
    """#
    static let steamDetails = #"""
    {"1145360": {"success": true, "data": {"type": "game", "name": "Hades", "steam_appid": 1145360, "short_description": "Defy the god of the dead as you hack and slash out of the Underworld in this rogue-like dungeon crawler from the creators of Bastion, Transistor, and Pyre.", "developers": ["Supergiant Games"], "publishers": ["Supergiant Games"], "genres": [{"id": "1", "description": "Action"}, {"id": "23", "description": "Indie"}, {"id": "3", "description": "RPG"}], "release_date": {"coming_soon": false, "date": "Sep 17, 2020"}, "header_image": "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/1145360/header.jpg?t=1758127023"}}}
    """#

    @Test func steamParsesItsStoreAnswers() async throws {
        StubProtocol.answers = ["/api/storesearch": (200, Data(Self.steamSearch.utf8)),
                                "/api/appdetails": (200, Data(Self.steamDetails.utf8))]
        let steam = SteamClient(session: StubProtocol.session)
        let hits = try await steam.search("hades")
        #expect(hits.map(\.name).prefix(2) == ["Hades II", "Hades"] && hits[1].id == 1145360 && hits[1].image != nil)
        let game = try #require(try await steam.details(appID: 1145360))
        #expect(game.name == "Hades" && game.developers == ["Supergiant Games"] && game.genres.contains("Action"))
        #expect(game.released == 1_600_300_800 && game.summary?.hasPrefix("Defy the god of the dead") == true)
        #expect(try await steam.exactMatch(for: "Hades", in: hits)?.id == 1145360)
    }

    @Test func steamGridDBSendsTheKeyAndReadsItsLists() async throws {
        StubProtocol.answers = [
            "/api/v2/search/autocomplete/Hades": (200, Data(#"{"success":true,"data":[{"id":5246,"name":"Hades","release_date":1600300800,"types":["steam"],"verified":true}]}"#.utf8)),
            "/api/v2/grids/game/5246": (200, Data(#"{"success":true,"page":0,"total":1,"limit":50,"data":[{"id":101,"score":0,"style":"alternate","width":600,"height":900,"nsfw":false,"humor":false,"notes":null,"mime":"image/png","language":"en","url":"https://cdn2.steamgriddb.com/grid/a.png","thumb":"https://cdn2.steamgriddb.com/thumb/a.jpg","lock":false,"epilepsy":false,"upvotes":3,"downvotes":0,"author":{"name":"x","steam64":"1","avatar":"https://x"}}]}"#.utf8)),
            "/api/v2/heroes/game/5246": (401, Data(#"{"success":false,"errors":["Unauthorized"]}"#.utf8)),
        ]
        let grid = SteamGridDBClient(key: "k3y", session: StubProtocol.session)
        let games = try await grid.search("Hades")
        #expect(games == [SGDBGame(id: 5246, name: "Hades", year: 2020)])
        #expect(StubProtocol.seenHeaders["Authorization"] == "Bearer k3y")
        let covers = try await grid.images(.cover, gameID: 5246)
        #expect(covers.map(\.id) == [101] && covers[0].thumb.lastPathComponent == "a.jpg")
        await #expect(throws: SGDBError.self) { try await grid.images(.hero, gameID: 5246) }
    }
}
