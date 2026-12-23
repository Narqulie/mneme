@preconcurrency import CoreSpotlight
import SwiftUI
import GRDB
import MnemeCore

@main
struct MnemeApp: App {
    let startupError: String?
    let model: LibraryModel
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        UserDefaults.standard.register(defaults: [LibraryModel.importSteamKey: true, LibraryModel.importHeroicKey: true])
        do {
            // Catalog first: library.db attaches it.
            let catalog = try CatalogDatabase.openWriter(at: MnemePaths.catalogDB)
            let pool = try LibraryDatabase.open(at: MnemePaths.libraryDB, catalogURL: MnemePaths.catalogDB)
            model = LibraryModel(pool: pool, catalog: catalog)
            startupError = nil
        } catch {
            model = LibraryModel(pool: nil, catalog: nil)
            startupError = String(describing: error)
        }
        Spotlight.model = model
        // `swift run` launches without a bundle; make it a regular, focusable app.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        // One library window: a second one would run a second import and sync.
        Window("Mneme", id: "main") {
            ContentView(model: model, startupError: startupError)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 760)
        .commands {
            // Every toolbar and sidebar action is also here, with the same symbol.
            // In the menu bar a symbol only shows with the title-and-icon label style.
            CommandGroup(after: .newItem) {
                Group {
                    Button("New Collection…", systemImage: "rectangle.stack.badge.plus") { model.naming = .new(entryID: nil) }
                        .keyboardShortcut("n")
                    Divider()
                    Button("Add Games…", systemImage: "plus") { model.importing = true }
                        .keyboardShortcut("o")
                    Button("Match Games Again", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await model.syncMetadata(retryMisses: true) }
                    }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                }
                .labelStyle(.titleAndIcon)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Find", systemImage: "magnifyingglass") { model.finding = true }
                    .keyboardShortcut("f")
                    .labelStyle(.titleAndIcon)
                    .disabled(model.couchMode)
            }
            CommandGroup(after: .toolbar) { ViewCommands(model: model).labelStyle(.titleAndIcon) }
            CommandMenu("Game") { GameCommands() }
            CommandGroup(replacing: .help) {
                Link("Mneme Help", destination: URL(string: "https://github.com/Narqulie/mneme#readme")!)
            }
        }
        Settings { SettingsView(model: model) }
    }
}

/// The open game page, published so the Game menu can list its actions and reach them by keyboard.
struct OpenGame {
    let game: GameItem
    let model: LibraryModel
    let page: GamePageActions
    let remove: () -> Void
}

extension FocusedValues {
    @Entry var openGame: OpenGame?
}

private struct GameCommands: View {
    @FocusedValue(\.openGame) private var open

    var body: some View {
        if let open {
            GameMenuItems(game: open.game, model: open.model, place: .menuBar(open.page), remove: open.remove)
        } else {
            // No game page is open: the main commands stay listed, dimmed, so the menu always reads the same.
            Group {
                Button("Play", systemImage: "play") {}.keyboardShortcut(.return)
                Button("Add to Favourites", systemImage: "heart") {}.keyboardShortcut("d")
                Divider()
                Button("Edit Details…", systemImage: "pencil") {}.keyboardShortcut("i")
                Button("Change Game…", systemImage: "magnifyingglass") {}
                Divider()
                Button("Remove from Library…", systemImage: "trash") {}.keyboardShortcut(.delete)
            }
            .labelStyle(.titleAndIcon)
            .disabled(true)
        }
    }
}

/// View menu: the open list's Sort and Filter, cover size, and couch mode.
private struct ViewCommands: View {
    let model: LibraryModel
    @FocusedValue(\.libraryView) private var list
    @AppStorage(CoverSize.key) private var size = CoverSize.standard

    var body: some View {
        Menu("Sort By", systemImage: "arrow.up.arrow.down") {
            if let list { SortPicker(sort: list.sort) }
        }
        .disabled(list == nil)
        Menu("Filter by Genre", systemImage: "line.3.horizontal.decrease") {
            if let list { GenrePicker(genre: list.genre, genres: list.genres) }
        }
        .disabled(list?.genres.isEmpty != false)
        Divider()
        Button("Zoom In", systemImage: "plus.magnifyingglass") {
            size = min(CoverSize.range.upperBound, size + CoverSize.step)
        }
        .keyboardShortcut("+")
        .disabled(size >= CoverSize.range.upperBound)
        Button("Zoom Out", systemImage: "minus.magnifyingglass") {
            size = max(CoverSize.range.lowerBound, size - CoverSize.step)
        }
        .keyboardShortcut("-")
        .disabled(size <= CoverSize.range.lowerBound)
        Divider()
        Button(model.couchMode ? "Leave Couch Mode" : "Couch Mode", systemImage: "sofa") { model.couchMode.toggle() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Divider()
    }
}

/// A game chosen in Spotlight arrives as a user activity, which SwiftUI does not pass to a `Window` scene.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let id = Spotlight.entryID(identifier) else { return false }
        MainActor.assumeIsolated { Spotlight.model?.requestedGame = id }
        return true
    }
}
