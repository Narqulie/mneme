import MnemeCore
import SwiftUI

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

/// The sheets only an open game page can show.
struct GamePageActions {
    let edit: () -> Void
    let changeArt: () -> Void
    let changeGame: () -> Void
}

/// Every action on one game, in one order, for the three places that list them.
struct GameMenuItems: View {
    enum Place {
        case cover                        // a cover's context menu: no page sheets
        case moreButton(GamePageActions)  // next to Play and the heart, so those two are left out
        case menuBar(GamePageActions)     // the Game menu: everything, with keyboard shortcuts
    }

    let game: GameItem
    let model: LibraryModel
    var place = Place.cover
    let remove: () -> Void

    private var page: GamePageActions? {
        switch place {
        case .cover: nil
        case .moreButton(let page), .menuBar(let page): page
        }
    }
    /// Shortcuts belong in the menu bar only, not in context menus.
    private func key(_ shortcut: KeyboardShortcut) -> KeyboardShortcut? {
        if case .menuBar = place { shortcut } else { nil }
    }

    var body: some View {
        // macOS menus show a symbol only with this label style; set here so all three places match.
        Group {
            if case .moreButton = place {} else {
                Button("Play", systemImage: "play") { Task { await model.play(game) } }
                    .keyboardShortcut(key(KeyboardShortcut(.return)))
                Button(game.favourite ? "Remove from Favourites" : "Add to Favourites",
                       systemImage: game.favourite ? "heart.slash" : "heart") { model.toggleFavourite(game) }
                    .keyboardShortcut(key(KeyboardShortcut("d")))
            }
            StatusMenu(game: game, model: model)
            CollectionMenu(game: game, model: model)
            if let page {
                Divider()
                Button("Edit Details…", systemImage: "pencil", action: page.edit)
                    .keyboardShortcut(key(KeyboardShortcut("i")))
                Button("Change Art…", systemImage: "photo", action: page.changeArt)
                Button("Reset Edits", systemImage: "arrow.uturn.backward") { model.resetEdits(game) }
                    .disabled(!game.edited)
                Divider()
                Button("Match Again", systemImage: "arrow.triangle.2.circlepath") { Task { await model.rematch(game) } }
                Button("Change Game…", systemImage: "magnifyingglass", action: page.changeGame)
                Button("Remove Match", systemImage: "xmark.circle") { model.removeMatch(game) }
                    .disabled(!game.matched)
            }
            Divider()
            if game.isFile {
                Button("Show in Finder", systemImage: "folder") { game.reveal() }
            }
            Button("Remove from Library…", systemImage: "trash", role: .destructive, action: remove)
                .keyboardShortcut(key(KeyboardShortcut(.delete)))
        }
        .labelStyle(.titleAndIcon)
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

extension View {
    /// "Remove from library?" for the game in `game`; the app or file itself stays. `removed` runs after.
    func confirmRemoval(of game: Binding<GameItem?>, model: LibraryModel, removed: @escaping () -> Void = {}) -> some View {
        confirmationDialog("Remove \(game.wrappedValue?.title ?? "this game") from your library?",
                           isPresented: Binding(get: { game.wrappedValue != nil }, set: { if !$0 { game.wrappedValue = nil } }),
                           titleVisibility: .visible) {
            Button("Remove from Library", role: .destructive) {
                if let item = game.wrappedValue { removed(); model.remove(item) }
            }
        } message: {
            Text("The app or file itself is not deleted. Your edits and launch history for it are.")
        }
    }
}
