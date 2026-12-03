import AppKit
import GRDB
import MnemeCore
import SwiftUI
import UniformTypeIdentifiers

/// What the interface shows for one game, from library.db.
struct GameItem: Identifiable, Hashable, Sendable {
    var entryID: Int64
    var id: Int64 { entryID }
    var matched: Bool
    var edited: Bool
    var favourite: Bool
    var status: GameStatus?
    var statusDate: Date?
    var customArt: Bool
    var lastPlayed: Date?
    var playTime: TimeInterval
    var weekTime: TimeInterval
    var title: String
    var year: Int?
    var genres: [String]
    var summary: String
    var path: String
    var kind: String            // app | executable | rom | stream | steam | heroic
    var platform: String?       // nil for Mac apps; see GamePlatform
    var developer: String?
    var coverURL: URL?
    var heroURL: URL?
    var hue: Double
    /// The app or file is not at its path (moved to another disk, deleted, or the disk is unplugged).
    var missing: Bool

    var colors: [Color] {
        [Color(hue: hue, saturation: 0.75, brightness: 0.95),
         Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.45)]
    }

    /// Stable across launches (String.hashValue is randomised per run).
    static func hue(for title: String) -> Double {
        Double(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
    }

    /// `art` maps a cached image's sha256 to its file, listed once per library update.
    init(entry: LibraryEntry, art: [String: URL]) {
        entryID = entry.id
        matched = entry.isMatched
        edited = entry.edited
        favourite = entry.favourite
        status = entry.status
        statusDate = entry.statusAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        customArt = entry.customArt
        lastPlayed = entry.lastPlayed.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        playTime = TimeInterval(entry.playSeconds)
        weekTime = TimeInterval(entry.weekSeconds)
        title = entry.title
        summary = entry.summary ?? ""
        year = entry.year
        genres = entry.genres?.components(separatedBy: ", ").filter { !$0.isEmpty } ?? []
        developer = entry.developer
        path = entry.path
        kind = entry.kind
        platform = entry.platform
        isFile = entry.isFile
        missing = entry.isFile && !FileManager.default.fileExists(atPath: entry.path)
        coverURL = entry.coverSHA.flatMap { art[$0] } ?? entry.localCover.map { URL(fileURLWithPath: $0) }
        heroURL = entry.heroSHA.flatMap { art[$0] }
        hue = Self.hue(for: entry.title)
    }

    var platformName: String { GamePlatform.displayName(platform) }
    /// False for a ROM whose system is not chosen yet: it belongs to no platform, not to Mac.
    var placed: Bool { platform != nil || kind != "rom" }
    /// A file on this Mac (not a stream or a Steam game), so Show in Finder applies.
    var isFile: Bool

    /// The cache names files `<sha256>.<ext>`; the extension is not stored, so list the folder.
    static func cachedArt() -> [String: URL] {
        let directory = MnemePaths.art
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Dictionary(names.map { (($0 as NSString).deletingPathExtension, directory.appendingPathComponent($0)) },
                          uniquingKeysWith: { first, _ in first })
    }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

@MainActor @Observable
final class LibraryModel {
    private(set) var items: [GameItem] = []
    /// A game page asked for from outside: Spotlight or a mneme:// link.
    var requestedGame: Int64?
    /// Full-screen browsing for a controller; see CouchMode.
    var couchMode = false
    /// Emulator picked per platform key; platforms without a pick use the first installed one.
    private(set) var emulators: [String: Emulator] = [:]
    private(set) var collections: [GameCollection] = []
    /// Sunshine hosts the Moonlight clients know, and whether each answered the last check (by platform key).
    private(set) var hosts: [StreamHost] = []
    private(set) var watched: [String] = []
    private var lastRescan = Date.distantPast
    private(set) var hostOnline: [String: Bool] = [:]
    /// A name being asked for: a new collection (with the game that asked, if any) or a rename.
    var naming: CollectionNaming?
    let installed = Installed.system
    private(set) var syncStatus: String?
    var notice: String?
    var failure: String?
    /// Add Games… file panel; the toolbar, empty state and File menu all open it.
    var importing = false

    private let pool: DatabasePool?
    private let catalog: DatabasePool?
    private var syncing = false
    /// A sync was asked for while one ran; run once more so new or re-placed games are not left out.
    private var syncAgain = false
    /// What the rerun must do first (⇧⌘R or a new key asked for while a sync ran).
    private var pendingRetry: (misses: Bool, steamOnly: Bool) = (false, false)

    init(pool: DatabasePool?, catalog: DatabasePool?) {
        self.pool = pool
        self.catalog = catalog
    }

    private var latest: [LibraryEntry] = []

    /// Builds `items` off the main thread: checking each file can stall on a sleeping disk or a dead share.
    private func rebuildItems() async {
        let entries = latest
        let built = await Task.detached { () -> [GameItem] in
            let art = GameItem.cachedArt()
            return entries.map { GameItem(entry: $0, art: art) }
        }.value
        guard entries == latest else { return }   // a newer update is already being built
        items = built
        Spotlight.index(items)
    }

    /// Keeps `items` in step with library.db for the life of the window.
    func observe() async {
        guard let pool else { return }
        let stream = ValueObservation.tracking { db in
            (try LibraryStore.entries(db), try LibraryStore.emulatorChoices(db), try LibraryStore.collections(db))
        }.values(in: pool)
        do {
            for try await (entries, choices, shelves) in stream {
                collections = shelves
                latest = entries
                await rebuildItems()
                emulators = choices
            }
        } catch {
            failure = String(describing: error)
        }
    }

    func add(_ urls: [URL]) {
        guard let pool else { return }
        Task {
            do {
                let result = try await Task.detached { try LibraryStore.add(urls: urls, to: pool) }.value
                flash(Self.describe(result))
                if result.added > 0 { await syncMetadata() }
            } catch {
                failure = String(describing: error)
            }
        }
    }

    /// Brings in the games Moonlight lists for its paired Sunshine hosts. Silent when Moonlight is absent.
    func importStreams() async {
        guard let pool else { return }
        do {
            let result = try await Task.detached { try LibraryStore.importStreams(Moonlight.games(), into: pool) }.value
            if result.added > 0 {
                flash("Added \(result.added) streamed \(result.added == 1 ? "game" : "games") from Moonlight")
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// mneme://game/<title or id> opens a game's page; mneme://play/<title or id> starts it.
    /// Shortcuts can run these with Open URL.
    func open(_ url: URL) async {
        guard url.scheme == "mneme", let action = url.host() else { return }
        let key = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // Read the library itself: on a cold launch the link arrives before `items` is filled.
        guard let pool, let entries = try? await pool.read({ try LibraryStore.entries($0) }),
              let entry = LibraryStore.pick(key, in: entries)
        else { failure = key.isEmpty ? "The link names no game." : "No single game called \(key) in your library."; return }
        requestedGame = entry.id
        if action == "play" { await play(GameItem(entry: entry, art: GameItem.cachedArt())) }
    }

    /// Follows moved apps and files, then adds what is new in the watched folders. Runs at launch and
    /// when Mneme comes to the front, at most every 30 seconds.
    func refreshFiles() async {
        guard let pool, Date().timeIntervalSince(lastRescan) > 30 else { return }
        lastRescan = Date()
        do {
            let result = try await Task.detached {
                try LibraryStore.relocateMoved(in: pool)
                return try LibraryStore.rescanWatched(in: pool)
            }.value
            watched = try await pool.read { try LibraryStore.watchedFolders($0) }
            await rebuildItems()   // a disk plugged in or out changes what is missing
            if result.added > 0 {
                flash("Added \(result.added) new \(result.added == 1 ? "game" : "games") from watched folders")
                await syncMetadata()
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    func setWatched(_ on: Bool, _ folder: URL) {
        guard let pool else { return }
        run { try LibraryStore.setWatched(on, folder: folder, in: pool) }
        lastRescan = .distantPast
        Task { await refreshFiles() }
    }

    /// Brings in games installed through Steam and through Heroic (GOG, Epic). Silent when neither is there.
    func importSteam() async {
        guard let pool else { return }
        do {
            let (steam, heroic) = try await Task.detached {
                (try LibraryStore.importSteam(SteamLibrary.installed(), into: pool),
                 try LibraryStore.importHeroic(HeroicLibrary.installed(), into: pool))
            }.value
            let parts = [(steam.added, "Steam"), (heroic.added, "Heroic")].filter { $0.0 > 0 }
                .map { "\($0.0) \($0.0 == 1 ? "game" : "games") from \($0.1)" }
            if !parts.isEmpty { flash("Added " + parts.joined(separator: " and ")) }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Re-reads the hosts from Moonlight and asks each whether it is up.
    func refreshHosts() async {
        let found = await Task.detached { Moonlight.hosts() }.value
        hosts = found
        await withTaskGroup(of: (String, Bool).self) { group in
            for host in found { group.addTask { (host.platform, await HostPower.isOnline(host)) } }
            for await (key, online) in group { hostOnline[key] = online }
        }
    }

    func host(for platform: String?) -> StreamHost? { hosts.first { $0.platform == platform } }

    func wake(_ host: StreamHost) {
        do {
            try HostPower.wake(host)
            flash("Waking \(host.name)…")
            Task {
                for _ in 0..<12 {   // a PC takes a while to boot; look for it for about a minute
                    try? await Task.sleep(for: .seconds(5))
                    if await HostPower.isOnline(host) { hostOnline[host.platform] = true; flash("\(host.name) is up"); return }
                }
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Looks up games that have no catalog match yet: Steam for Mac and streamed games, then TheGamesDB.
    /// Without a TheGamesDB key only Steam is asked, and ROMs wait for the key.
    /// `newKey`: a TheGamesDB key was just saved, so games only Steam was asked about get asked again.
    func syncMetadata(retryMisses: Bool = false, newKey: Bool = false) async {
        guard let sync = makeSync() else { return }
        pendingRetry.misses = pendingRetry.misses || retryMisses
        pendingRetry.steamOnly = pendingRetry.steamOnly || newKey
        guard !syncing else { syncAgain = true; return }
        syncing = true
        defer {
            syncing = false
            if syncAgain { syncAgain = false; Task { await syncMetadata() } }
        }
        let retry = pendingRetry
        pendingRetry = (false, false)
        do {
            if retry.misses { try await sync.retryMisses() }
            if retry.steamOnly { try await sync.forgetSteamOnlyMisses() }
            let report = try await sync.syncPending { [weak self] done, total in
                Task { @MainActor in self?.syncStatus = done < total ? "Fetching metadata \(done + 1) of \(total)…" : nil }
            }
            let keyHint = report.waitingForKey > 0 || (Keychain.tgdbKey() == nil && report.noMatch > 0)
            syncStatus = report.stoppedEarly
                ?? (keyHint ? "Add a TheGamesDB key in Settings for ROMs and games Steam doesn't list." : nil)
            if report.matched + report.noMatch > 0 {
                flash("Matched \(report.matched), \(report.noMatch) not found"
                    + (report.remainingAllowance.map { " · \($0) lookups left this month" } ?? ""))
            }
        } catch {
            syncStatus = nil
            failure = error.localizedDescription
        }
    }

    // MARK: Per-game actions

    private func makeSync() -> MetadataSync? {
        guard let pool, let catalog else { return nil }
        return MetadataSync(service: Keychain.tgdbKey().map { TGDBClient(key: $0) }, steam: SteamClient(),
                            catalog: catalog, library: pool, artDirectory: MnemePaths.art)
    }

    private func flash(_ text: String, for duration: Duration = .seconds(3)) {
        notice = text
        AccessibilityNotification.Announcement(text).post()
        Task { try? await Task.sleep(for: duration); if notice == text { notice = nil } }
    }

    private func run(_ work: () throws -> Void) {
        do { try work() } catch { failure = error.localizedDescription }
    }

    func play(_ item: GameItem) async {
        do {
            // A sleeping host is woken first; Moonlight connects once it is up.
            if item.kind == "stream", hostOnline[item.platform ?? ""] == false, let host = host(for: item.platform),
               host.mac != nil {
                try? HostPower.wake(host)
            }
            let plan = try LaunchPlan.make(kind: item.kind, path: item.path, platform: item.platform,
                                           chosen: item.platform.flatMap { emulators[$0] }, installed: installed)
            let app = try await Launcher.run(plan)
            if item.kind == "stream", case .open(let target) = plan, target.isFileURL {
                // Moonlight Enhanced opens on its host page but cannot be told the game; hand over the name
                // Sunshine uses, which is what its search finds (the title here may be edited or from the catalog).
                let name = StreamAddress(item.path)?.app ?? item.title
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
                flash("Moonlight Enhanced is open. \(name) is copied: paste it into its search field.", for: .seconds(8))
            }
            if let pool { try? LibraryStore.markPlayingIfNew(entryID: item.entryID, in: pool) }
            if let pool, let session = try? LibraryStore.recordLaunch(entryID: item.entryID, in: pool) {
                track(session, app: app)
            }
        } catch {
            failure = "Can't launch \(item.title). \(error.localizedDescription)"
        }
    }

    /// Open sessions by the process that runs them. A session ends when that app quits, or when another
    /// game starts in the same app (Moonlight Enhanced, OpenEmu: one game at a time). A game opened in
    /// Terminal, or one still running when Mneme quits, gets no end and does not count towards play time.
    private var openSessions: [pid_t: [Int64]] = [:]
    private var quitObserver: NSObjectProtocol?

    private func track(_ session: Int64, app: NSRunningApplication?) {
        guard let app, let pool else { return }
        let pid = app.processIdentifier
        let earlier = openSessions[pid] ?? []
        if !earlier.isEmpty { run { try LibraryStore.endSessions(earlier, in: pool) } }
        openSessions[pid] = [session]
        guard quitObserver == nil else { return }
        quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = quit.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let ended = self.openSessions.removeValue(forKey: pid), let pool = self.pool else { return }
                self.run { try LibraryStore.endSessions(ended, in: pool) }
            }
        }
    }

    /// The emulator that will run this platform: the pick if installed, else the first installed one.
    func emulator(for platform: GamePlatform) -> Emulator? {
        installed.emulator(for: platform, chosen: emulators[platform.key])
    }

    func setEmulator(_ emulator: Emulator, for platform: GamePlatform) {
        guard let pool else { return }
        run { try LibraryStore.setEmulator(emulator, for: platform.key, in: pool) }
    }

    func setPlatform(_ platform: GamePlatform, for item: GameItem) {
        guard let pool else { return }
        run { try LibraryStore.setPlatform(platform.key, entryID: item.entryID, in: pool) }
        Task { await syncMetadata() }
    }

    func setArt(_ data: Data, ext: String, kind: ArtKind, _ item: GameItem) {
        guard let pool else { return }
        run { try LibraryStore.setCustomArt(data, ext: ext, kind: kind, entryID: item.entryID, artDirectory: MnemePaths.art, in: pool) }
    }

    /// Uses a dropped or chosen file as art. Only a local image file is read (not a web link, not a disc image),
    /// and off the main thread. Returns false when it is not one.
    @discardableResult
    func setArt(from url: URL, kind: ArtKind, _ item: GameItem) async -> Bool {
        guard url.isFileURL, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return false }
        let data = await Task.detached { try? Data(contentsOf: url) }.value
        guard let data, NSImage(data: data) != nil else { return false }
        setArt(data, ext: url.pathExtension, kind: kind, item)
        return true
    }

    func clearArt(_ item: GameItem) {
        guard let pool else { return }
        run { try LibraryStore.clearCustomArt(entryID: item.entryID, in: pool) }
    }

    func setStatus(_ status: GameStatus?, _ item: GameItem) {
        guard let pool else { return }
        run { try LibraryStore.setStatus(status, entryID: item.entryID, in: pool) }
    }

    func toggleFavourite(_ item: GameItem) {
        let id = item.entryID
        guard let pool else { return }
        run { try LibraryStore.setFavourite(!item.favourite, entryID: id, in: pool) }
    }

    func remove(_ item: GameItem) {
        let id = item.entryID
        guard let pool else { return }
        run { try LibraryStore.remove(entryID: id, in: pool) }
        flash("Removed \(item.title) from your library")
    }

    func saveEdits(_ changes: [EditableField: String?], for item: GameItem) {
        let id = item.entryID
        guard let pool else { return }
        run { try LibraryStore.setEdits(changes, entryID: id, in: pool) }
    }

    // MARK: Collections

    func finishNaming(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let pool, let naming, !name.isEmpty else { naming = nil; return }
        switch naming {
        case .new(let entryID): run { try LibraryStore.createCollection(name, adding: entryID, in: pool) }
        case .rename(let collection): run { try LibraryStore.renameCollection(collection.id, to: name, in: pool) }
        }
        self.naming = nil
    }

    func deleteCollection(_ collection: GameCollection) {
        guard let pool else { return }
        run { try LibraryStore.deleteCollection(collection.id, in: pool) }
    }

    func setMember(_ member: Bool, _ item: GameItem, _ collection: GameCollection) {
        guard let pool else { return }
        run { try LibraryStore.setMember(member, entryID: item.entryID, collectionID: collection.id, in: pool) }
    }

    func removeMatch(_ item: GameItem) {
        guard let pool else { return }
        run { try LibraryStore.removeMatch(entryID: item.entryID, in: pool) }
    }

    func resetEdits(_ item: GameItem) {
        let id = item.entryID
        guard let pool else { return }
        run { try LibraryStore.resetEdits(entryID: id, in: pool) }
    }

    func rematch(_ item: GameItem) async {
        let id = item.entryID
        guard item.placed else { flash("Choose a system for this game first"); return }
        guard let sync = makeSync() else { return }
        syncStatus = "Matching \(item.title)…"
        defer { syncStatus = nil }
        do {
            switch try await sync.rematch(entryID: id) {
            case .matched(let name): flash("Matched to \(name)")
            case .noMatch: flash("No exact match found. Use Change Game… to pick one by hand")
            case .keptManual: flash("You picked this game by hand, so it was left alone")
            }
        } catch { failure = error.localizedDescription }
    }

    /// Close listings kept from the search that found no exact match. Reading them costs no lookup.
    func suggestions(for item: GameItem) -> [MatchCandidate] {
        let id = item.entryID
        guard let pool else { return [] }
        return (try? MetadataSync.suggestions(for: id, in: pool)) ?? []
    }

    func candidates(for query: String, platform: String?) async throws -> [MatchCandidate] {
        guard let sync = makeSync() else { throw TGDBError.noKey }
        return try await sync.candidates(for: query, platform: platform)
    }

    func choose(_ candidate: MatchCandidate, for item: GameItem) async {
        let id = item.entryID
        guard let sync = makeSync() else { return }
        syncStatus = "Applying \(candidate.title)…"
        defer { syncStatus = nil }
        do {
            try await sync.choose(candidate, for: id)
            flash("Matched to \(candidate.title)")
        } catch { failure = error.localizedDescription }
    }

    static func describe(_ result: AddResult) -> String {
        var parts: [String] = []
        if result.added > 0 { parts.append("Added \(result.added) \(result.added == 1 ? "game" : "games")") }
        if result.skipped > 0 { parts.append("\(result.skipped) already in your library") }
        if result.ignored > 0 { parts.append("\(result.ignored) not a game Mneme can open") }
        return parts.isEmpty ? "Nothing to add" : parts.joined(separator: ", ")
    }
}

enum Launcher {
    /// Carries out a plan from `LaunchPlan.make`. Apps start normally; a bare executable opens in
    /// Terminal, which is what the system does for a Unix executable.
    /// Returns the app that runs the game, for play time; nil for an executable opened in Terminal.
    static func run(_ plan: LaunchPlan) async throws -> NSRunningApplication? {
        switch plan {
        case .open(let url) where url.pathExtension == "app":
            return try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        case .open(let url):
            guard NSWorkspace.shared.open(url) else { throw Refused(path: url.path) }
            return nil
        case .openWith(let file, let app):
            return try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
        case .launch(let app, let arguments):
            // Through Launch Services, not as a child process: the app gets its own privacy prompts
            // (Local Network for Moonlight), and a new instance so the arguments are not dropped.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = true
            return try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    }

    struct Refused: LocalizedError {
        let path: String
        var errorDescription: String? { "macOS would not open \(path)." }
    }
}

enum CollectionNaming: Identifiable {
    case new(entryID: Int64?)
    case rename(GameCollection)
    var id: String {
        switch self {
        case .new(let entryID): "new-\(entryID ?? 0)"
        case .rename(let collection): "rename-\(collection.id)"
        }
    }
}

/// "Add to Collection" for a game's menus: a check per collection and New Collection….
struct CollectionMenu: View {
    let game: GameItem
    let model: LibraryModel

    var body: some View {
        Menu("Add to Collection", systemImage: "rectangle.stack.badge.plus") {
            ForEach(model.collections) { collection in
                Toggle(collection.name, isOn: Binding(
                    get: { collection.entries.contains(game.entryID) },
                    set: { model.setMember($0, game, collection) }))
            }
            if !model.collections.isEmpty { Divider() }
            Button("New Collection…") { model.naming = .new(entryID: game.entryID) }
        }
    }
}

/// Backlog status for a game's menus: one check at a time, or none.
struct StatusMenu: View {
    let game: GameItem
    let model: LibraryModel

    var body: some View {
        Picker("Status", systemImage: game.status?.symbol ?? "circle.dashed", selection: Binding(
            get: { game.status }, set: { model.setStatus($0, game) })) {
            Text("None").tag(GameStatus?.none)
            ForEach(GameStatus.allCases, id: \.self) { Label($0.name, systemImage: $0.symbol).tag(GameStatus?.some($0)) }
        }
        .pickerStyle(.menu)
    }
}
