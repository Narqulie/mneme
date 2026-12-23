import MnemeCore
import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case library, favourites, recent, needsALook
    case platform(String?)   // a GamePlatform key or stream:<host>; nil for Mac apps
    case collection(Int64)
    case status(GameStatus)

    var title: String {
        switch self {
        case .library: "Library"
        case .favourites: "Favourites"
        case .recent: "Recently Played"
        case .needsALook: "Needs a Look"
        case .platform(let key): GamePlatform.displayName(key)
        case .collection: "Collection"   // ContentView shows the collection's own name
        case .status(let status): status.name
        }
    }
    var symbol: String {
        switch self {
        case .library: "square.grid.2x2"
        case .favourites: "heart"
        case .recent: "clock"
        case .needsALook: "questionmark.circle"
        case .platform(let key): GamePlatform.symbol(key)
        case .collection: "rectangle.stack"
        case .status(let status): status.symbol
        }
    }

    /// For remembering the list between launches. A platform key may itself contain a colon (stream:<host>).
    var storageKey: String {
        switch self {
        case .library: "library"
        case .favourites: "favourites"
        case .recent: "recent"
        case .needsALook: "needsALook"
        case .platform(nil): "mac"
        case .platform(let key?): "platform:" + key
        case .collection(let id): "collection:\(id)"
        case .status(let status): "status:" + status.rawValue
        }
    }

    init?(storageKey: String) {
        let parts = storageKey.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count > 1 ? parts[1] : nil) {
        case ("library", nil): self = .library
        case ("favourites", nil): self = .favourites
        case ("recent", nil): self = .recent
        case ("needsALook", nil): self = .needsALook
        case ("mac", nil): self = .platform(nil)
        case ("platform", let key?): self = .platform(key)
        case ("collection", let id?): guard let id = Int64(id) else { return nil }; self = .collection(id)
        case ("status", let raw?): guard let status = GameStatus(rawValue: raw) else { return nil }; self = .status(status)
        default: return nil
        }
    }
    static let storage = "sidebarSelection"
}

struct ContentView: View {
    @Bindable var model: LibraryModel
    let startupError: String?

    /// Opens on the list shown last time.
    @State private var selection: SidebarItem? =
        SidebarItem(storageKey: UserDefaults.standard.string(forKey: SidebarItem.storage) ?? "") ?? .library
    @State private var deleting: GameCollection?
    @State private var path: [Int64] = []
    @State private var wasFullScreen = false
    @State private var frameBeforeCouch: NSRect?
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var dropTargeted = false

    /// Platform keys in the library, Mac first, then by name.
    private var platforms: [String?] {
        func order(_ key: String?) -> String { key == nil ? "" : GamePlatform.displayName(key) }
        return Set(model.items.filter(\.placed).map(\.platform)).sorted { order($0) < order($1) }
    }

    private var visible: [GameItem] {
        var list = model.items
        switch selection {
        case .favourites: list = list.filter(\.favourite)
        case .needsALook: list = list.filter { !$0.matched }
        case .platform(let key): list = list.filter { $0.placed && $0.platform == key }
        case .recent: list = list.filter { $0.lastPlayed != nil }   // the grid sorts by last played
        case .status(let status): list = list.filter { $0.status == status }
        case .collection(let id):
            let members = model.collections.first { $0.id == id }?.entries ?? []
            list = list.filter { members.contains($0.entryID) }
        default: break
        }
        if !search.isEmpty {
            // "stalker" finds "S.T.A.L.K.E.R. 2": compare titles the way matching does, punctuation and case aside.
            let wanted = TitleMatcher.normalize(search)
            list = list.filter { $0.title.localizedCaseInsensitiveContains(search) || TitleMatcher.normalize($0.title).contains(wanted) }
        }
        return list
    }

    /// A sidebar row. The tag goes after the badge: the other way round the List cannot select it.
    private func row(_ item: SidebarItem, count: Int) -> some View {
        Label(title(item), systemImage: item.symbol)
            .badge(count)
            .tag(item)
    }

    /// A streaming host: green when it answered the last check, with Wake in its menu.
    private func hostRow(_ host: StreamHost, count: Int) -> some View {
        let online = model.hostOnline[host.platform]
        return Label {
            Text(host.name)
        } icon: {
            Image(systemName: "play.tv")
                .foregroundStyle(online == true ? Color.green : Color.secondary)
        }
        .badge(count)
        .help(online == true ? "\(host.name) is up" : online == false ? "\(host.name) is asleep or off" : "Checking \(host.name)…")
        .accessibilityValue(online == true ? "online" : "offline")
        .contextMenu {
            // A context menu leaves out what cannot be done now instead of dimming it.
            Group {
                if host.mac != nil, online == false {
                    Button("Wake \(host.name)", systemImage: "power") { model.wake(host) }
                }
                Button("Stream Desktop", systemImage: "display") { Task { await model.streamDesktop(host) } }
                Button("Check Again", systemImage: "arrow.clockwise") { Task { await model.refreshHosts() } }
            }
            .labelStyle(.titleAndIcon)
        }
        .tag(SidebarItem.platform(host.platform))
    }

    private func title(_ item: SidebarItem) -> String {
        if case .collection(let id) = item { return model.collections.first { $0.id == id }?.name ?? "Collection" }
        return item.title
    }

    private var emptyTitle: String {
        switch selection {
        case .favourites: "No favourites yet"
        case .needsALook: "Nothing needs a look"
        case .recent: "Nothing played yet"
        case .collection: "Nothing in this collection"
        case .status(let status): "Nothing marked \(status.name)"
        default: "No games here"
        }
    }

    private var emptyHint: String {
        switch selection {
        case .favourites: "Click the heart on a game to keep it here."
        case .needsALook: "Games with no catalog match show up here."
        case .recent: "Games you start from Mneme show up here."
        case .collection: "Right-click a cover, or use More on a game page, and choose Add to Collection."
        case .status: "Right-click a cover, or use More on a game page, and choose a Status."
        default: "Nothing in this list yet."
        }
    }

    private var sidebar: some View {
        // Standard List in a split view: the system supplies the floating glass sidebar.
        List(selection: $selection) {
            row(.library, count: model.items.count)
            row(.favourites, count: model.items.filter(\.favourite).count)
            row(.recent, count: 0)
            row(.needsALook, count: model.items.filter { !$0.matched }.count)
            // Only worth a section once the library spans more than one platform.
            if platforms.count > 1 {
                Section("Platforms") {
                    ForEach(platforms, id: \.self) { key in
                        if let host = model.host(for: key) {
                            hostRow(host, count: model.items.filter { $0.placed && $0.platform == key }.count)
                        } else {
                            row(.platform(key), count: model.items.filter { $0.placed && $0.platform == key }.count)
                        }
                    }
                }
            }
            // Only the statuses in use, so a new library has no empty Backlog section.
            let statuses = GameStatus.allCases.filter { status in model.items.contains { $0.status == status } }
            if !statuses.isEmpty {
                Section("Backlog") {
                    ForEach(statuses, id: \.self) { status in
                        row(.status(status), count: model.items.filter { $0.status == status }.count)
                    }
                }
            }
            Section {
                ForEach(model.collections) { collection in
                    row(.collection(collection.id), count: collection.entries.count)
                        .contextMenu {
                            Group {
                                Button("Rename…", systemImage: "pencil") { model.naming = .rename(collection) }
                                Button("Delete Collection…", systemImage: "trash", role: .destructive) { deleting = collection }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                }
            } header: {
                HStack {
                    Text("Collections")
                    Spacer()
                    Button("New Collection", systemImage: "plus") { model.naming = .new(entryID: nil) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("New Collection")
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        // Background work reports here, where Mail and Photos put theirs, not over the covers.
        .safeAreaInset(edge: .bottom) {
            if let status = model.syncStatus { SyncStatus(text: status, progress: model.syncProgress) }
        }
        .confirmationDialog("Delete the collection “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Collection", role: .destructive) {
                guard let collection = deleting else { return }
                if selection == .collection(collection.id) { selection = .library }
                model.deleteCollection(collection)
            }
        } message: {
            Text("Its games stay in your library.")
        }
    }

    private var detail: some View {
        NavigationStack(path: $path) {
            Group {
                if let startupError {
                    ContentUnavailableView("Database failed to open",
                        systemImage: "exclamationmark.triangle", description: Text(startupError))
                } else if model.items.isEmpty {
                    ContentUnavailableView {
                        Label("No games yet", systemImage: "tray")
                    } description: {
                        Text("Drop apps, ROMs or folders here. Games from Steam, Heroic and Moonlight are added on their own.")
                    } actions: {
                        Button("Add Games…", systemImage: "plus") { model.importing = true }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                    }
                } else if visible.isEmpty, !search.isEmpty {
                    ContentUnavailableView.search(text: search)   // the system's "No Results for …"
                } else if visible.isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: selection?.symbol ?? "tray",
                                           description: Text(emptyHint))
                } else {
                    LibraryGrid(games: visible, model: model,
                                showsFeatured: selection == .library && search.isEmpty,
                                sortKey: (selection ?? .library).storageKey,
                                sort: selection == .recent ? .lastPlayed : .name)
                        .id(selection)   // each list has its own sort and starts with no genre filter
                }
            }
            .navigationTitle(selection.map(title) ?? "Library")
            // Resolve by id so the page follows edits, matches and favourites as the library changes.
            .navigationDestination(for: Int64.self) { id in
                if let game = model.items.first(where: { $0.id == id }) {
                    GameDetail(game: game, model: model)
                } else {
                    ContentUnavailableView("This game is no longer in your library", systemImage: "tray")
                }
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search games")
        .searchFocused($searching)
        .onChange(of: model.finding) { if model.finding { model.finding = false; searching = true } }
        .toolbar {
            // Library-level action: only on the grid, so a game page's toolbar holds that game's actions.
            if path.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Games…", systemImage: "plus") { model.importing = true }
                }
            }
        }
        .overlay {
            if model.couchMode {
                CouchMode(model: model) { model.couchMode = false }
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: model.couchMode)
        .toolbarVisibility(model.couchMode ? .hidden : .automatic, for: .windowToolbar)
        .onChange(of: model.couchMode) {
            // Couch mode fills the screen; leaving it restores the window as it was.
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true })
            else { return }
            let full = window.styleMask.contains(.fullScreen)
            if model.couchMode {
                wasFullScreen = full
                if !full { frameBeforeCouch = window.frame; window.toggleFullScreen(nil) }
            } else if full, !wasFullScreen {
                window.toggleFullScreen(nil)
            }
        }
        // Full screen ends at the window's smallest size, not the one it had.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let frame = frameBeforeCouch, let window = note.object as? NSWindow else { return }
            frameBeforeCouch = nil
            window.setFrame(frame, display: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .couchInput)) { note in
            if note.object as? CouchInput == .toggle { model.couchMode.toggle() }
        }
        .task { ControllerInput.shared.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshFiles(); await model.refreshHosts() }
        }
        .onChange(of: model.requestedGame, initial: true) {
            guard let id = model.requestedGame else { return }
            model.requestedGame = nil
            search = ""
            path = [id]
        }
        .onOpenURL { url in Task { await model.open(url) } }
        // A sidebar choice always shows that list, even from a game page.
        .onChange(of: selection) {
            path = []
            UserDefaults.standard.set(selection?.storageKey, forKey: SidebarItem.storage)
        }
        // The last game of a system went, or a streaming PC was renamed: its row is gone, so show the library.
        .onChange(of: platforms) {
            if case .platform(let key) = selection, platforms.count < 2 || !platforms.contains(key) { selection = .library }
        }
        // Typing a search while a game is open shows the results, not the game.
        .onChange(of: search) { if !search.isEmpty { path = [] } }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .fileImporter(isPresented: $model.importing,
                      allowedContentTypes: [.application, .unixExecutable, .folder, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
        .overlay { if dropTargeted { DropHint() } }
        .overlay(alignment: .top) { if let notice = model.notice { Toast(text: notice) } }
        .animation(.smooth, value: dropTargeted)
        .animation(.smooth, value: model.notice)
        .task {
            Task {
                await model.importStreams(); await model.refreshFiles()
                await model.syncMetadata()
            }
            Task {
                while !Task.isCancelled {   // host status: now, then once a minute while Mneme is in front
                    if NSApp.isActive { await model.refreshHosts() }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            await model.observe()
        }
        .sheet(item: $model.naming) { naming in
            CollectionNameSheet(naming: naming) { model.finishNaming($0) } cancel: { model.naming = nil }
        }
        // The title says what happened; a generic heading over the same sentence adds nothing.
        .alert(model.failure ?? "", isPresented: .init(
            get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") {}
        }
    }
}

/// Transient control-layer feedback while dragging: a glass panel over a tinted rim.
private struct DropHint: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28)
                .strokeBorder(Color.accentColor.opacity(0.8), style: .init(lineWidth: 3, dash: [10, 8]))
                .padding(10)
            Label("Drop to add to your library", systemImage: "plus.circle.fill")
                .font(.title2.weight(.semibold))
                .padding(.horizontal, 28).padding(.vertical, 20)
                .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: .rect(cornerRadius: 28))
        }
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(0.97)))
    }
}

/// Status of background work at the foot of the sidebar: a bar while a sync counts through games.
private struct SyncStatus: View {
    let text: String
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress { ProgressView(value: progress).controlSize(.small) }
            // No fixedSize: the split view measures the sidebar at almost no width, and text that insists on its
            // full height there makes the whole window's content taller than the window.
            Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct Toast: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 12)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }
}

/// Asks for a collection's name: new, or a rename with the current name filled in.
private struct CollectionNameSheet: View {
    let naming: CollectionNaming
    let done: (String) -> Void
    let cancel: () -> Void
    @State private var name = ""

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Co-op, Short sessions, …"))
                .onSubmit { done(name) }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .navigationTitle(isRename ? "Rename Collection" : "New Collection")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            ToolbarItem(placement: .confirmationAction) {
                Button(isRename ? "Rename" : "Create") { done(name) }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { if case .rename(let collection) = naming { name = collection.name } }
    }

    private var isRename: Bool { if case .rename = naming { true } else { false } }
}
