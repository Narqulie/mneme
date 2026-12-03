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
