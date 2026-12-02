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
            CommandGroup(after: .newItem) {
                Button("Add Games…") { model.importing = true }
                    .keyboardShortcut("o")
                Button("Match Games Again") { Task { await model.syncMetadata(retryMisses: true) } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                Button(model.couchMode ? "Leave Couch Mode" : "Couch Mode") { model.couchMode.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandMenu("Game") { GameCommands() }
        }
        Settings { SettingsView(model: model) }
    }
}

/// What the open game page can do. The page publishes it; the Game menu calls it, so every
/// toolbar action on that page is also in the menu bar and reachable by keyboard.
struct GameActions {
    let favourite: Bool
    let play: () -> Void
    let toggleFavourite: () -> Void
    let edit: () -> Void
    let changeGame: () -> Void
    let remove: () -> Void
}

extension FocusedValues {
    @Entry var gameActions: GameActions?
}

private struct GameCommands: View {
    @FocusedValue(\.gameActions) private var actions

    var body: some View {
        Button("Play") { actions?.play() }
            .keyboardShortcut(.return)
            .disabled(actions == nil)
        Button(actions?.favourite == true ? "Remove from Favourites" : "Add to Favourites") { actions?.toggleFavourite() }
            .keyboardShortcut("d")
            .disabled(actions == nil)
        Divider()
        Button("Edit Details…") { actions?.edit() }
            .keyboardShortcut("i")
            .disabled(actions == nil)
        Button("Change Game…") { actions?.changeGame() }
            .disabled(actions == nil)
        Divider()
        Button("Remove from Library…") { actions?.remove() }
            .keyboardShortcut(.delete)
            .disabled(actions == nil)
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
