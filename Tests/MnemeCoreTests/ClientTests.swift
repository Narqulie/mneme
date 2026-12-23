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

    /// Shapes from the TheGamesDB v1 documentation; an empty list comes as [] where a filled one is an object.
    @Test func theGamesDBReadsSearchesImagesAndRefusals() async throws {
        StubProtocol.answers = [
            "/v1/Games/ByGameName": (200, Data(#"""
                {"code":200,"status":"Success","data":{"count":1,"games":[{"id":136,"game_title":"Super Mario World","release_date":"1991-08-13","platform":6,"overview":"Dinosaur Land.","developers":[6037],"genres":null}]},
                 "include":{"boxart":{"base_url":{"original":"https://cdn.thegamesdb.net/images/original/","large":"https://cdn.thegamesdb.net/images/large/"},"data":{"136":[{"id":1,"type":"boxart","side":"back","filename":"boxart/back/136-1.jpg","resolution":null},{"id":2,"type":"boxart","side":"front","filename":"boxart/front/136-1.jpg","resolution":"1000x700"}]}},"platform":{"6":{"id":6,"name":"Super Nintendo (SNES)","alias":"snes"}}},
                 "remaining_monthly_allowance":812,"extra_allowance":0}
                """#.utf8)),
            "/v1/Games/Images": (200, Data(#"{"code":200,"data":{"count":0,"base_url":{"large":"https://cdn.thegamesdb.net/images/large/"},"images":[]},"remaining_monthly_allowance":811}"#.utf8)),
            "/v1/Genres": (200, Data(#"{"data":{"count":1,"genres":{"15":{"id":15,"name":"Platform"}}}}"#.utf8)),
            "/v1/Developers": (403, Data()),
        ]
        let client = TGDBClient(key: "k3y", session: StubProtocol.session)
        let search = try await client.games(named: "Super Mario World", platforms: [6])
        #expect(search.games == [TGDBGame(id: 136, gameTitle: "Super Mario World", releaseDate: "1991-08-13", platform: 6,
                                          overview: "Dinosaur Land.", developers: [6037])])
        #expect(search.platforms == [6: "Super Nintendo (SNES)"] && search.remaining == 812)
        #expect(search.boxart[136]?.first { $0.side == "front" }?.filename == "boxart/front/136-1.jpg")
        #expect(search.imageBase == "https://cdn.thegamesdb.net/images/large/")
        #expect(try await client.images(gameID: 136).images.isEmpty)
        await #expect(throws: TGDBError.quotaExhausted) { try await client.references() }   // a wrong key and a used-up allowance look the same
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
