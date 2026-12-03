@preconcurrency import GameController
import MnemeCore
import SwiftUI

/// A command from a controller or the keyboard, whichever is in hand.
enum CouchInput: Equatable {
    case left, right, up, down, play, back, favourite, previousShelf, nextShelf, toggle
}

/// Full-screen browsing from the sofa: big art, one row of covers, a controller or the arrow keys.
/// Left and right pick a game, up and down (or the shoulder buttons) switch shelves, A plays,
/// Y favourites, B leaves.
struct CouchMode: View {
    let model: LibraryModel
    let exit: () -> Void

    @State private var shelfName: String?   // by name: shelves come and go (Playing appears after the first Play)
    @State private var index = 0
    @FocusState private var focused: Bool

    private struct Shelf { let name: String; let games: [GameItem] }

    private var shelves: [Shelf] {
        let items = model.items.filter(\.placed)
        let recent = items.filter { $0.lastPlayed != nil }.sorted { $0.lastPlayed! > $1.lastPlayed! }
        var out = [Shelf(name: "Playing", games: items.filter { $0.status == .playing }
                            .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }),
                   Shelf(name: "Continue Playing", games: Array(recent.prefix(12))),
                   Shelf(name: "Favourites", games: items.filter(\.favourite)),
                   Shelf(name: "All Games", games: items)]
        out += model.collections.map { collection in
            Shelf(name: collection.name, games: items.filter { collection.entries.contains($0.entryID) })
        }
        return out.filter { !$0.games.isEmpty }
    }

    private var shelf: Int { shelves.firstIndex { $0.name == shelfName } ?? 0 }
    private var current: Shelf? { shelves.isEmpty ? nil : shelves[shelf] }
    private var game: GameItem? {
        guard let games = current?.games, !games.isEmpty else { return nil }
        return games[min(index, games.count - 1)]
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
            VStack(alignment: .leading, spacing: 28) {
                shelfTabs
                Spacer()
                if let game { details(game) }
                coverRow
                hints
            }
            .padding(48)
        }
        .background(.black)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .escape, .space]) { press in
            switch press.key {
            case .leftArrow: handle(.left)
            case .rightArrow: handle(.right)
            case .upArrow: handle(.up)
            case .downArrow: handle(.down)
            case .return: handle(.play)
            case .space: handle(.favourite)
            default: handle(.back)
            }
            return .handled
        }
        .onReceive(NotificationCenter.default.publisher(for: .couchInput)) { note in
            if let input = note.object as? CouchInput { handle(input) }
        }
        .animation(.smooth(duration: 0.25), value: index)
        .animation(.smooth(duration: 0.3), value: shelf)
    }

    private func handle(_ input: CouchInput) {
        let count = current?.games.count ?? 0
        let shown = shelf
        switch input {
        case .left: index = max(0, min(index, count - 1) - 1)
        case .right: index = max(0, min(count - 1, index + 1))
        case .up, .previousShelf: if shown > 0 { shelfName = shelves[shown - 1].name; index = 0 }
        case .down, .nextShelf: if shown < shelves.count - 1 { shelfName = shelves[shown + 1].name; index = 0 }
        case .play: if let game { Task { await model.play(game) } }
        case .favourite: if let game { model.toggleFavourite(game) }
        case .back: exit()
        case .toggle: break   // ContentView opens and closes couch mode
        }
    }

    // MARK: Parts

    /// Art fills the screen behind everything; `Color.clear` sizes it, so large art cannot push the layout.
    private var backdrop: some View {
        Color.clear.overlay {
            if let game {
                Group {
                    if let hero = game.heroURL ?? game.coverURL {
                        AsyncImage(url: hero) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() }
                        }
                    } else {
                        LinearGradient(colors: game.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .id(game.id)
                .transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55), .black.opacity(0.92)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var shelfTabs: some View {
        HStack(spacing: 10) {
            ForEach(Array(shelves.enumerated()), id: \.offset) { offset, item in
                let lit = offset == shelf
                Text(item.name)
                    .font(.title3.weight(lit ? .bold : .medium))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .glassEffect(lit ? .regular.tint(.accentColor) : .regular, in: .capsule)
            }
        }
    }

    private func details(_ game: GameItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(game.title)
                .font(.system(size: 56, weight: .heavy, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.5)
            Text([game.platformName, game.year.map(String.init), game.playTime > 0 ? PlayTime.text(game.playTime) + " played" : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.title3).foregroundStyle(.secondary)
            if !game.summary.isEmpty {
                Text(game.summary).font(.title3).lineLimit(2).frame(maxWidth: 820, alignment: .leading)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .shadow(radius: 8)
    }

    private var coverRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 22) {
                    ForEach(Array((current?.games ?? []).enumerated()), id: \.element.id) { offset, item in
                        let selected = offset == min(index, (current?.games.count ?? 1) - 1)
                        CoverArt(game: item)
                            .frame(width: 150, height: 200)
                            .clipShape(.rect(cornerRadius: 14))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(.white, lineWidth: selected ? 4 : 0)
                            }
                            .overlay(alignment: .topTrailing) {
                                if item.favourite {
                                    Image(systemName: "heart.fill").foregroundStyle(.pink).padding(8).shadow(radius: 3)
                                }
                            }
                            .scaleEffect(selected ? 1.12 : 1)
                            .shadow(color: .black.opacity(selected ? 0.6 : 0.3), radius: selected ? 18 : 6, y: 8)
                            .id(offset)
                            .onTapGesture { index = offset }
                    }
                }
                .padding(.vertical, 24).padding(.horizontal, 12)
            }
            .scrollIndicators(.never)
            .onChange(of: index) { proxy.scrollTo(index, anchor: .center) }
            .onChange(of: shelf) { proxy.scrollTo(0, anchor: .leading) }
        }
    }

    private var hints: some View {
        HStack(spacing: 22) {
            hint("A", "Play"); hint("Y", "Favourite"); hint("LB RB", "Shelf"); hint("B", "Leave")
            Spacer()
            Text("Arrows, Return, Space and Esc work too").foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func hint(_ button: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(button).font(.callout.bold()).padding(.horizontal, 7).padding(.vertical, 2)
                .background(.white.opacity(0.18), in: .capsule)
            Text(label)
        }
    }
}

extension Notification.Name {
    static let couchInput = Notification.Name("MnemeCouchInput")
}

/// Turns game controller buttons into `CouchInput` notifications. The Menu button opens and closes
/// couch mode from anywhere in the app; the other buttons act only while it is open.
@MainActor
final class ControllerInput {
    static let shared = ControllerInput()
    private var lastStickMove = Date.distantPast

    func start() {
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { _ in
            // Attach to the current list rather than send the notification's controller across actors.
            MainActor.assumeIsolated { GCController.controllers().forEach(self.attach) }
        }
        GCController.controllers().forEach(attach)
    }

    private func send(_ input: CouchInput) {
        NotificationCenter.default.post(name: .couchInput, object: input)
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        func on(_ button: GCControllerButtonInput?, _ input: CouchInput) {
            button?.pressedChangedHandler = { _, _, pressed in
                if pressed { MainActor.assumeIsolated { self.send(input) } }
            }
        }
        on(pad.dpad.left, .left); on(pad.dpad.right, .right); on(pad.dpad.up, .up); on(pad.dpad.down, .down)
        on(pad.buttonA, .play); on(pad.buttonB, .back); on(pad.buttonY, .favourite)
        on(pad.leftShoulder, .previousShelf); on(pad.rightShoulder, .nextShelf)
        on(pad.buttonMenu, .toggle)
        // The stick moves one step per push; while it moves further it steps again at most every 0.2 s.
        pad.leftThumbstick.valueChangedHandler = { _, x, y in
            MainActor.assumeIsolated {
                guard max(abs(x), abs(y)) > 0.6, Date().timeIntervalSince(self.lastStickMove) > 0.2 else { return }
                self.lastStickMove = Date()
                self.send(abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .up : .down))
            }
        }
    }
}
