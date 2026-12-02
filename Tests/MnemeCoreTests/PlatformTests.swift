import Foundation
import GRDB
import Testing
@testable import MnemeCore

@Suite struct PlatformTests {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-platform-\(UUID().uuidString)")

    func touch(_ path: String) throws -> URL {
        let url = temp.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        return url
    }

    func library() throws -> DatabasePool {
        _ = try CatalogDatabase.openWriter(at: temp.appendingPathComponent("catalog.db"))
        return try LibraryDatabase.open(at: temp.appendingPathComponent("library.db"),
                                        catalogURL: temp.appendingPathComponent("catalog.db"))
    }

    @Test func platformComesFromExtensionOrFromTheFolderForSharedTypes() {
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/Super Metroid.sfc"))??.key == "snes")
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/PS1/Crash (USA).cue"))??.key == "psx")
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/Games/GameCube/x/Metroid Prime.iso"))??.key == "gamecube")
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/Downloads/thing.iso")) == .some(nil))   // a ROM, system unknown
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/readme.txt")) == nil)                  // not a ROM
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/Genesis/Sonic.md"))??.key == "genesis")
        #expect(GamePlatform.detect(URL(fileURLWithPath: "/r/project/README.md")) == .some(nil))  // only a system folder places .md
    }

    @Test func folderScanFindsRomsWithAKnownSystemAndCleansTitles() throws {
        _ = try touch("Roms/SNES/Super Mario World (USA) [!].sfc")
        _ = try touch("Roms/PS1/Crash Bandicoot (USA).cue")
        _ = try touch("Roms/PS1/Crash Bandicoot (USA) (Track 1).bin")   // a track of the .cue, not a game
        _ = try touch("Roms/loose.iso")
        let found = GameScanner.candidates(in: temp.appendingPathComponent("Roms"))
            .sorted { $0.title < $1.title }
        #expect(found.map(\.title) == ["Crash Bandicoot", "Super Mario World"])
        #expect(found.map(\.platform) == ["psx", "snes"])
        #expect(found.allSatisfy { $0.kind == "rom" })
        // Dropped on its own, an unplaced disc image is still taken, without a system.
        let single = GameScanner.candidates(in: temp.appendingPathComponent("Roms/loose.iso"))
        #expect(single.count == 1 && single[0].platform == nil)
    }

    @Test func launchPlanPicksChosenThenFirstInstalledEmulator() throws {
        let rom = try touch("Roms/Super Metroid.sfc")
        let apps = temp.appendingPathComponent("Applications")
        let cores = temp.appendingPathComponent("cores")
        let installed = Installed(applications: [apps], retroArchCores: cores)
        func plan(_ chosen: Emulator? = nil) throws -> LaunchPlan {
            try LaunchPlan.make(kind: "rom", path: rom.path, platform: "snes", chosen: chosen, installed: installed)
        }

        #expect(throws: LaunchPlan.Failure.noEmulator("Super Nintendo")) { try plan() }

        _ = try touch("Applications/OpenEmu.app/Contents/Info.plist")
        #expect(try plan() == .openWith(file: rom, app: apps.appendingPathComponent("OpenEmu.app")))

        _ = try touch("Applications/RetroArch.app/Contents/Info.plist")
        let core = try touch("cores/snes9x_libretro.dylib")
        #expect(try plan() == .run(executable: apps.appendingPathComponent("RetroArch.app/Contents/MacOS/RetroArch"),
                                   arguments: ["-L", core.path, rom.path]))
        #expect(try plan(.openEmu) == .openWith(file: rom, app: apps.appendingPathComponent("OpenEmu.app")))
        // A pick that is no longer installed falls back to what is.
        #expect(try plan(.app("bsnes-standalone")) == plan())

        #expect(throws: LaunchPlan.Failure.noPlatform) {
            try LaunchPlan.make(kind: "rom", path: rom.path, platform: nil, chosen: nil, installed: installed)
        }
    }

    @Test func moonlightGamesAreReadFromItsPreferences_andStreamPlanUsesItsCli() throws {
        let plist: [String: Any] = [
            "hosts.size": 1, "hosts.1.uuid": "ABCD", "hosts.1.hostname": "GamingPC",
            "hosts.1.apps.size": 3,
            "hosts.1.apps.1.name": "Cyberpunk 2077", "hosts.1.apps.1.id": 1, "hosts.1.apps.1.hidden": false,
            "hosts.1.apps.2.name": "Hidden Thing", "hosts.1.apps.2.id": 2, "hosts.1.apps.2.hidden": true,
            "hosts.1.apps.3.name": "The Witcher 3: Wild Hunt", "hosts.1.apps.3.id": 3, "hosts.1.apps.3.hidden": false,
        ]
        let prefs = temp.appendingPathComponent("moonlight.plist")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: prefs)
        let art = try touch("boxart/ABCD/1.png")

        let games = Moonlight.games(preferences: prefs, boxart: temp.appendingPathComponent("boxart"))
        #expect(games.map(\.name) == ["Cyberpunk 2077", "The Witcher 3: Wild Hunt"])
        #expect(games[0].boxart == art && games[1].boxart == nil)

        let address = games[1].address
        #expect(StreamAddress(address.path) == address)                 // survives the colon and spaces
        #expect(address.platform == "stream:GamingPC" && GamePlatform.displayName(address.platform) == "GamingPC")

        let apps = temp.appendingPathComponent("Applications")
        _ = try touch("Applications/Moonlight.app/Contents/Info.plist")
        let plan = try LaunchPlan.make(kind: "stream", path: address.path, platform: address.platform, chosen: nil,
                                       installed: Installed(applications: [apps], retroArchCores: temp))
        #expect(plan == .run(executable: apps.appendingPathComponent("Moonlight.app/Contents/MacOS/Moonlight"),
                             arguments: ["stream", "ABCD", "The Witcher 3: Wild Hunt"]))
    }

    @Test func streamImportAddsOnce_andARemovedGameStaysRemoved() throws {
        let pool = try library()
        let games = [StreamGame(hostID: "ABCD", hostName: "GamingPC", appID: 1, name: "Teardown", boxart: nil),
                     StreamGame(hostID: "ABCD", hostName: "GamingPC", appID: 2, name: "Desktop", boxart: nil)]
        #expect(try LibraryStore.importStreams(games, into: pool).added == 2)
        #expect(try LibraryStore.importStreams(games, into: pool).added == 0)

        let desktop = try pool.read { try LibraryStore.entries($0) }.first { $0.title == "Desktop" }!
        #expect(desktop.platform == "stream:GamingPC" && desktop.kind == "stream")
        try LibraryStore.remove(entryID: desktop.id, in: pool)
        #expect(try LibraryStore.importStreams(games, into: pool).added == 0)
        #expect(try pool.read { try LibraryStore.entries($0) }.map(\.title) == ["Teardown"])
    }

    @Test func romMatchesOnlyItsOwnSystem_andWaitsWhenTheSystemIsUnknown() async throws {
        let pool = try library()
        let catalog = try CatalogDatabase.openWriter(at: temp.appendingPathComponent("catalog.db"))
        _ = try LibraryStore.add(urls: [try touch("Roms/SNES/Tetris.sfc"), try touch("Downloads/Tetris.iso")], to: pool)
        let stub = StubService()
        stub.searches["Tetris"] = TGDBSearch(
            games: [.init(id: 1, gameTitle: "Tetris", platform: 4, overview: "Game Boy"),
                    .init(id: 2, gameTitle: "Tetris", platform: 6, overview: "SNES")],
            imageBase: "https://cdn.test/", boxart: [:], platforms: [4: "Game Boy", 6: "SNES"], remaining: 900)
        let sync = MetadataSync(service: stub, catalog: catalog, library: pool,
                                artDirectory: temp.appendingPathComponent("art"), pause: .zero)

        let report = try await sync.syncPending()
        #expect(report.matched == 1 && stub.searchCalls == ["Tetris"])       // the .iso was not looked up
        let entries = try await pool.read { try LibraryStore.entries($0) }
        #expect(entries.first { $0.platform == "snes" }?.summary == "SNES")

        let iso = entries.first { $0.platform == nil }!
        try LibraryStore.setPlatform("gb", entryID: iso.id, in: pool)
        #expect(try await sync.syncPending().matched == 1)
        let matched = try await pool.read { try LibraryStore.entries($0) }
        #expect(matched.first { $0.id == iso.id }?.summary == "Game Boy")
    }
}
