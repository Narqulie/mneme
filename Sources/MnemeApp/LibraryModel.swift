import AppKit
import GRDB
import MnemeCore
import SwiftUI
import UniformTypeIdentifiers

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
    /// Sunshine hosts Moonlight knows, and whether each answered the last check (by platform key).
    private(set) var hosts: [StreamHost] = []
    private(set) var watched: [String] = []
    /// Games removed by hand that Settings can bring back.
    private(set) var removed: [RemovedGame] = []
    static let importSteamKey = "importSteam", importHeroicKey = "importHeroic"
    private var lastRescan = Date.distantPast
    private(set) var hostOnline: [String: Bool] = [:]
    /// A name being asked for: a new collection (with the game that asked, if any) or a rename.
    var naming: CollectionNaming?
    let installed = Installed.system
    private(set) var syncStatus: String?
    /// How far a metadata sync is, 0 to 1; nil when nothing countable is running.
    private(set) var syncProgress: Double?
    var notice: String?
    var failure: String?
    /// Add Games… file panel; the toolbar, empty state and File menu all open it.
    var importing = false
    /// Edit > Find; the window moves the keyboard to its search field.
    var finding = false

    private let pool: DatabasePool?
    private let catalog: DatabasePool?
    private var syncing = false
    private var coversRepaired = false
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
            let art = GameItem.cachedArt(), installed = GameItem.installedByLaunchers()
            return entries.map { GameItem(entry: $0, art: art, installed: installed) }
        }.value
        guard entries == latest else { return }   // a newer update is already being built
        items = built
        Spotlight.index(items)
    }

    /// Keeps `items` in step with library.db for the life of the window.
    func observe() async {
        guard let pool else { return }
        let stream = ValueObservation.tracking { db in
            (try LibraryStore.entries(db), try LibraryStore.emulatorChoices(db), try LibraryStore.collections(db),
             try LibraryStore.removed(db))
        }.values(in: pool)
        do {
            for try await (entries, choices, shelves, gone) in stream {
                collections = shelves
                removed = gone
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
        if action == "play" { await play(GameItem(entry: entry, art: GameItem.cachedArt(), installed: GameItem.installedByLaunchers())) }
    }

    /// Adds newly installed launcher games, follows moved apps and files, then adds what is new in the watched
    /// folders. Runs at launch and when Mneme comes to the front, at most every 30 seconds.
    func refreshFiles() async {
        guard let pool, Date().timeIntervalSince(lastRescan) > 30 else { return }
        lastRescan = Date()
        await importLaunchers()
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
        write { try LibraryStore.setWatched(on, folder: folder, in: $0) }
        lastRescan = .distantPast
        Task { await refreshFiles() }
    }

    /// Brings in games installed through Steam and through Heroic (GOG, Epic), each unless turned off in Settings.
    /// Silent when neither is there.
    func importLaunchers() async {
        guard let pool else { return }
        let defaults = UserDefaults.standard
        let steamOn = defaults.bool(forKey: Self.importSteamKey), heroicOn = defaults.bool(forKey: Self.importHeroicKey)
        do {
            let (steam, heroic) = try await Task.detached {
                (steamOn ? try LibraryStore.importSteam(SteamLibrary.installed(), into: pool) : AddResult(),
                 heroicOn ? try LibraryStore.importHeroic(HeroicLibrary.installed(), into: pool) : AddResult())
            }.value
            let parts = [(steam.added, "Steam"), (heroic.added, "Heroic")].filter { $0.0 > 0 }
                .map { "\($0.0) \($0.0 == 1 ? "game" : "games") from \($0.1)" }
            if !parts.isEmpty {
                flash("Added " + parts.joined(separator: " and "))
                Task { await syncMetadata() }   // not awaited: a sync takes minutes and the caller has more to do
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Brings a removed game back: a file is added again; a Moonlight, Steam or Heroic game is imported
    /// again whatever the import switches say, since it was asked for by name.
    func restore(_ game: RemovedGame) {
        guard let pool else { return }
        Task {
            do {
                let added = try await Task.detached { () -> Int in
                    try LibraryStore.restore(path: game.path, in: pool)
                    if game.isFile { return try LibraryStore.add(urls: [URL(fileURLWithPath: game.path)], to: pool).added }
                    if StreamAddress(game.path) != nil {
                        return try LibraryStore.importStreams(Moonlight.games().filter { $0.address.path == game.path }, into: pool).added
                    }
                    if game.path.hasPrefix("steam://") {
                        return try LibraryStore.importSteam(SteamLibrary.installed().filter { $0.path == game.path }, into: pool).added
                    }
                    return try LibraryStore.importHeroic(HeroicLibrary.installed().filter { $0.path == game.path }, into: pool).added
                }.value
                if added > 0 { flash("\(game.title) is back in the library"); await syncMetadata() }
                else { flash("\(game.title) is not installed or listed any more, so there is nothing to bring back.", for: .seconds(6)) }
            } catch {
                failure = error.localizedDescription
            }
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

    /// Streams the host's Sunshine "Desktop" app, to start a game by hand when its menu entry will not launch.
    func streamDesktop(_ host: StreamHost) async {
        do {
            if hostOnline[host.platform] == false, host.mac != nil { try? HostPower.wake(host) }
            guard let moonlight = installed.moonlight else { throw LaunchPlan.Failure.noMoonlight }
            _ = try await Launcher.run(.launch(app: moonlight, arguments: ["stream", host.uuid, "Desktop"]))
        } catch {
            failure = "Can't stream the desktop of \(host.name). \(error.localizedDescription)"
        }
    }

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
            let repairCovers = !coversRepaired
            coversRepaired = true
            let report = try await sync.syncPending(repairCovers: repairCovers) { [weak self] done, total in
                Task { @MainActor in
                    self?.syncStatus = done < total ? "Fetching details for game \(done + 1) of \(total)" : nil
                    self?.syncProgress = done < total ? Double(done) / Double(total) : nil
                }
            }
            syncProgress = nil
            let keyHint = report.waitingForKey > 0 || (Keychain.tgdbKey() == nil && report.noMatch > 0)
            syncStatus = report.stoppedEarly
                ?? (keyHint ? "Add a TheGamesDB key in Settings for ROMs and games Steam doesn't list." : nil)
            if report.matched + report.noMatch + report.failed > 0 {
                flash("Matched \(report.matched), \(report.noMatch) not found"
                    + (report.failed > 0 ? ", \(report.failed) failed and will be tried again" : "")
                    + (report.remainingAllowance.map { " · \($0) lookups left this month" } ?? ""))
            }
        } catch {
            syncStatus = nil
            syncProgress = nil
            failure = error.localizedDescription
        }
    }

    // MARK: Helpers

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

    /// A library write from a menu or button; a failure shows the alert.
    private func write(_ work: (DatabasePool) throws -> Void) {
        guard let pool else { return }
        run { try work(pool) }
    }

    // MARK: Per-game actions

    func play(_ item: GameItem) async {
        do {
            // A sleeping host is woken first; Moonlight connects once it is up.
            if item.kind == .stream, hostOnline[item.platform ?? ""] == false, let host = host(for: item.platform),
               host.mac != nil {
                try? HostPower.wake(host)
            }
            let plan = try LaunchPlan.make(kind: item.kind, path: item.path, platform: item.platform,
                                           chosen: item.platform.flatMap { emulators[$0] }, installed: installed)
            let app = try await Launcher.run(plan)
            if let pool { try? LibraryStore.markPlayingIfNew(entryID: item.entryID, in: pool) }
            if let pool, let session = try? LibraryStore.recordLaunch(entryID: item.entryID, in: pool) {
                track(session, app: app)
            }
        } catch {
            failure = "Can't launch \(item.title). \(error.localizedDescription)"
        }
    }

    /// Open sessions by the process that runs them. A session ends when that app quits, or when another
    /// game starts in the same app (Moonlight, OpenEmu: one game at a time). A game opened in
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
        write { try LibraryStore.setEmulator(emulator, for: platform.key, in: $0) }
    }

    func setPlatform(_ platform: GamePlatform, for item: GameItem) {
        write { try LibraryStore.setPlatform(platform.key, entryID: item.entryID, in: $0) }
        Task { await syncMetadata() }
    }

    func setArt(_ data: Data, ext: String, kind: ArtKind, _ item: GameItem) {
        write { try LibraryStore.setCustomArt(data, ext: ext, kind: kind, entryID: item.entryID, artDirectory: MnemePaths.art, in: $0) }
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
        write { try LibraryStore.clearCustomArt(entryID: item.entryID, in: $0) }
    }

    func setStatus(_ status: GameStatus?, _ item: GameItem) {
        write { try LibraryStore.setStatus(status, entryID: item.entryID, in: $0) }
    }

    func toggleFavourite(_ item: GameItem) {
        write { try LibraryStore.setFavourite(!item.favourite, entryID: item.entryID, in: $0) }
    }

    func remove(_ item: GameItem) {
        write { try LibraryStore.remove(entryID: item.entryID, in: $0) }
        flash("Removed \(item.title) from your library")
    }

    func saveEdits(_ changes: [EditableField: String?], for item: GameItem) {
        write { try LibraryStore.setEdits(changes, entryID: item.entryID, in: $0) }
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
        write { try LibraryStore.deleteCollection(collection.id, in: $0) }
    }

    func setMember(_ member: Bool, _ item: GameItem, _ collection: GameCollection) {
        write { try LibraryStore.setMember(member, entryID: item.entryID, collectionID: collection.id, in: $0) }
    }

    func removeMatch(_ item: GameItem) {
        write { try LibraryStore.removeMatch(entryID: item.entryID, in: $0) }
    }

    func resetEdits(_ item: GameItem) {
        write { try LibraryStore.resetEdits(entryID: item.entryID, in: $0) }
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
            case .notAsked: flash(item.kind == .rom ? "ROMs need a TheGamesDB key in Settings" : "The catalog is busy. Try again in a few minutes")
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
