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
        #expect(try plan() == .launch(app: apps.appendingPathComponent("RetroArch.app"), arguments: ["-L", core.path, rom.path]))
        #expect(try plan(.openEmu) == .openWith(file: rom, app: apps.appendingPathComponent("OpenEmu.app")))
        // A pick that is no longer installed falls back to what is.
        #expect(try plan(.app("bsnes-standalone")) == plan())

        #expect(throws: LaunchPlan.Failure.noPlatform) {
            try LaunchPlan.make(kind: "rom", path: rom.path, platform: nil, chosen: nil, installed: installed)
        }
    }

    @Test func streamedGamesComeFromBothMoonlightClients_onceEach() throws {
        // moonlight-qt: flat Qt preferences.
        let plist: [String: Any] = [
            "hosts.size": 1, "hosts.1.uuid": "ABCD", "hosts.1.hostname": "GamingPC",
            "hosts.1.apps.size": 3,
            "hosts.1.apps.1.name": "Cyberpunk 2077", "hosts.1.apps.1.id": 1, "hosts.1.apps.1.hidden": false,
            "hosts.1.apps.2.name": "Hidden Thing", "hosts.1.apps.2.id": 2, "hosts.1.apps.2.hidden": true,
            "hosts.1.apps.3.name": "The Witcher 3: Wild Hunt", "hosts.1.apps.3.id": 3, "hosts.1.apps.3.hidden": false,
        ]
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let prefs = temp.appendingPathComponent("moonlight.plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: prefs)
        let qtArt = try touch("qt/ABCD/3.png")

        // Moonlight Enhanced: its Core Data tables, with a custom host name and one game both clients know.
        let store = temp.appendingPathComponent("Moonlight_macOS.sqlite")
        try DatabaseQueue(path: store.path).write { db in
            try db.execute(sql: """
                CREATE TABLE ZHOST (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT, ZNAME TEXT, ZCUSTOMNAME TEXT);
                CREATE TABLE ZAPP (Z_PK INTEGER PRIMARY KEY, ZHOST INTEGER, ZID TEXT, ZNAME TEXT, ZHIDDEN INTEGER);
                INSERT INTO ZHOST VALUES (1, 'ABCD', 'DESKTOP-1', 'Living Room');
                INSERT INTO ZAPP VALUES (1, 1, '1', 'Cyberpunk 2077', 0), (2, 1, '9', 'Teardown', 0), (3, 1, '7', 'Hidden', 1);
                """)
        }
        let enhancedArt = try touch("enhanced/ABCD/1.png")

        let sources = Moonlight.Sources(qtPreferences: prefs, qtBoxart: temp.appendingPathComponent("qt"),
                                        enhancedStore: store, enhancedBoxart: temp.appendingPathComponent("enhanced"))
        let games = Moonlight.games(from: sources)
        #expect(games.map(\.name) == ["Cyberpunk 2077", "Teardown", "The Witcher 3: Wild Hunt"])
        #expect(games[0].boxart == enhancedArt && games[0].hostName == "Living Room")   // Enhanced wins
        #expect(games[2].boxart == qtArt && games[2].hostName == "Living Room")   // one PC, one name

        let address = games[2].address
        #expect(StreamAddress(address.path)?.app == "The Witcher 3: Wild Hunt")   // survives the colon and spaces
        #expect(!address.path.contains("Living"))                                 // the host name is not in the path
    }

    @Test func streamPlanOpensMoonlightEnhanced_elseStartsTheGameWithMoonlight() throws {
        let path = StreamAddress(host: "ABCD", hostName: "GamingPC", app: "Teardown").path
        let apps = temp.appendingPathComponent("Applications")
        var registered: [String: URL] = [:]   // what Launch Services would find by bundle id
        var launchLinks = false
        func plan() throws -> LaunchPlan {
            let known = registered, links = launchLinks
            let installed = Installed(applications: [apps], retroArchCores: temp, byBundleID: { known[$0] },
                                      opensScheme: { $0 == "moonlight-enhanced" && links })
            return try LaunchPlan.make(kind: "stream", path: path, platform: "stream:GamingPC", chosen: nil, installed: installed)
        }
        #expect(throws: LaunchPlan.Failure.noMoonlight) { try plan() }
        _ = try touch("Applications/Moonlight.app/Contents/Info.plist")   // some other app named Moonlight
        #expect(throws: LaunchPlan.Failure.noMoonlight) { try plan() }
        registered[Moonlight.qtBundleID] = apps.appendingPathComponent("Moonlight.app")
        #expect(try plan() == .launch(app: apps.appendingPathComponent("Moonlight.app"), arguments: ["stream", "ABCD", "Teardown"]))
        registered[Moonlight.enhancedBundleID] = URL(fileURLWithPath: "/Elsewhere/MoonlightEnhanced.app")
        #expect(try plan() == .open(URL(fileURLWithPath: "/Elsewhere/MoonlightEnhanced.app")))
        launchLinks = true   // a Moonlight Enhanced that takes moonlight-enhanced://launch links
        #expect(try plan() == .open(URL(string: "moonlight-enhanced://launch?host=ABCD&app=Teardown")!))
    }

    @Test func streamImportAddsOnce_followsAHostRename_andARemovedGameStaysRemoved() throws {
        let pool = try library()
        let games = [StreamGame(hostID: "ABCD", hostName: "GamingPC", name: "Teardown", boxart: nil),
                     StreamGame(hostID: "ABCD", hostName: "GamingPC", name: "Desktop", boxart: nil)]
        #expect(try LibraryStore.importStreams(games, into: pool).added == 2)
        let renamed = games.map { StreamGame(hostID: $0.hostID, hostName: "Den", name: $0.name, boxart: nil) }
        #expect(try LibraryStore.importStreams(renamed, into: pool).added == 0)
        #expect(try pool.read { try LibraryStore.entries($0) }.allSatisfy { $0.platform == "stream:Den" })

        let desktop = try pool.read { try LibraryStore.entries($0) }.first { $0.title == "Desktop" }!
        #expect(desktop.kind == "stream")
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
        let sync = MetadataSync(service: stub, steam: nil, catalog: catalog, library: pool,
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

@Suite struct HostTests {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mneme-hosts-\(UUID().uuidString)")

    @Test func hostsMergeBothClients_andTheWakePacketIsStandard() async throws {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let mac: [UInt8] = [0x04, 0x9F, 0xA4, 0x04, 0x9A, 0x00]
        let plist: [String: Any] = ["hosts.size": 1, "hosts.1.uuid": "ABCD", "hosts.1.hostname": "DESKTOP-1",
                                    "hosts.1.localaddress": "127.0.0.1", "hosts.1.manualaddress": "100.64.0.9",
                                    "hosts.1.mac": Data(mac)]
        let prefs = temp.appendingPathComponent("moonlight.plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: prefs)
        let store = temp.appendingPathComponent("Moonlight_macOS.sqlite")
        try await DatabaseQueue(path: store.path).write { db in
            try db.execute(sql: """
                CREATE TABLE ZHOST (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT, ZNAME TEXT, ZCUSTOMNAME TEXT, ZLOCALADDRESS TEXT, ZMAC TEXT);
                INSERT INTO ZHOST VALUES (1, 'abcd', 'DESKTOP-1', 'GamingPC', '127.0.0.1', '');
                """)
        }
        let sources = Moonlight.Sources(qtPreferences: prefs, qtBoxart: temp, enhancedStore: store, enhancedBoxart: temp)
        let hosts = Moonlight.hosts(from: sources)
        #expect(hosts.count == 1)
        #expect(hosts[0].name == "GamingPC" && hosts[0].platform == "stream:GamingPC")
        #expect(hosts[0].addresses == ["127.0.0.1", "100.64.0.9"] && hosts[0].mac == mac)   // MAC from moonlight-qt
        #expect(Moonlight.parseMAC(DatabaseValue(value: "04:9f:a4:04:9a:00")!) == mac)

        let packet = HostPower.magicPacket(mac)
        #expect(packet.count == 102 && packet.prefix(6).allSatisfy { $0 == 0xFF } && Array(packet[96...]) == mac)
        let nobody = StreamHost(uuid: "X", name: "X", addresses: ["127.0.0.1"], mac: nil)
        let online = await HostPower.isOnline(nobody, timeout: 1)
        #expect(online == false)
        #expect(throws: HostPower.WakeError.noMAC("X")) { try HostPower.wake(nobody) }
    }
}
