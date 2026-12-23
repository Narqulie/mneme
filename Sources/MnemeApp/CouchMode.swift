@preconcurrency import GameController
import MnemeCore
import SwiftUI

/// A command from a controller or the keyboard, whichever is in hand.
enum CouchInput: Equatable {
    case left, right, up, down, play, back, favourite, toggle
}

/// Full-screen browsing from the sofa: big art, one row of covers, a controller or the arrow keys.
/// Left and right pick a game, up and down (or the shoulder buttons) switch shelves, A plays,
/// Y favourites, B leaves.
struct CouchMode: View {
    let model: LibraryModel
    let exit: () -> Void

    @State private var shelfID: String?     // by id: shelves come and go (Playing appears after the first Play)
    @State private var selected: Int64?     // by id: a game that is played moves to the front of its shelf
    @State private var index = 0            // where the selection stays when that game leaves the shelf
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Shelf: Identifiable { let id: String; let name: String; let games: [GameItem] }

    private var shelves: [Shelf] {
        let items = model.items.filter(\.placed)
        let recent = items.filter { $0.lastPlayed != nil }.sorted { $0.lastPlayed! > $1.lastPlayed! }
        var out = [Shelf(id: "playing", name: "Playing", games: items.filter { $0.status == .playing }
                            .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }),
                   Shelf(id: "recent", name: "Continue Playing", games: Array(recent.prefix(12))),
                   Shelf(id: "favourites", name: "Favourites", games: items.filter(\.favourite)),
                   Shelf(id: "all", name: "All Games", games: items)]
        out += model.collections.map { collection in
            Shelf(id: "collection-\(collection.id)", name: collection.name, games: items.filter { collection.entries.contains($0.entryID) })
        }
        return out.filter { !$0.games.isEmpty }
    }

    private var current: Shelf? { shelves.first { $0.id == shelfID } ?? shelves.first }
    private var position: Int {
        let games = current?.games ?? []
        return games.firstIndex { $0.id == selected } ?? max(0, min(index, games.count - 1))
    }
    private var game: GameItem? {
        guard let games = current?.games, !games.isEmpty else { return nil }
        return games[position]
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
        // Always dark, like a media player: the art is the page, and text has to read on it in either appearance.
        .environment(\.colorScheme, .dark)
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
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: position)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: current?.id)
    }

    private func handle(_ input: CouchInput) {
        // Controller buttons do not reach the error alert, so Play and Back close it.
        if model.failure != nil {
            if input == .play || input == .back { model.failure = nil }
            return
        }
        switch input {
        case .left: select(position - 1)
        case .right: select(position + 1)
        case .up: changeShelf(by: -1)
        case .down: changeShelf(by: 1)
        case .play: if let game { select(position); Task { await model.play(game) } }
        case .favourite: if let game { select(position); model.toggleFavourite(game) }
        case .back: exit()
        case .toggle: break   // ContentView opens and closes couch mode
        }
    }

    /// Picks the game at `offset`, or the nearest one. The shelf is kept too, so Playing appearing first does not take over.
    private func select(_ offset: Int) {
        guard let current, !current.games.isEmpty else { return }
        shelfID = current.id
        index = max(0, min(offset, current.games.count - 1))
        selected = current.games[index].id
    }

    private func show(_ shelf: Shelf) { shelfID = shelf.id; selected = nil; index = 0 }

    private func changeShelf(by step: Int) {
        let shelves = shelves
        guard let shown = shelves.firstIndex(where: { $0.id == current?.id }), shelves.indices.contains(shown + step) else { return }
        show(shelves[shown + step])
    }

    // MARK: Parts

    /// Art fills the screen behind everything; `Color.clear` sizes it, so large art cannot push the layout.
    private var backdrop: some View {
        Color.clear.overlay {
            if let game {
                Group {
                    if let hero = game.heroURL ?? game.coverURL {
                        AsyncImage(url: hero) { phase in
                            // A cover stands in for wide art the way it does on a game page: blurred.
                            if let image = phase.image {
                                image.resizable().scaledToFill().blur(radius: game.heroURL == nil ? 40 : 0, opaque: true)
                            }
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

    /// Shelves and Leave: the only glass on the page, in one container, with the system button styles.
    private var shelfTabs: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(shelves) { item in
                    let pick = { show(item); focused = true }
                    if item.id == current?.id {
                        Button(item.name, action: pick).buttonStyle(.glassProminent).accessibilityAddTraits(.isSelected)
                    } else {
                        Button(item.name, action: pick).buttonStyle(.glass)
                    }
                }
                Spacer()
                Button("Leave Couch Mode", systemImage: "xmark", action: exit)
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                    .help("Leave Couch Mode")
            }
            .font(.title3.weight(.medium))
            .controlSize(.large)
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
                // Lazy: a plain HStack decodes every cover in the library at once.
                LazyHStack(spacing: 22) {
                    ForEach(Array((current?.games ?? []).enumerated()), id: \.element.id) { offset, item in
                        let selected = offset == position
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
                            // The pointer works like the controller: pick a cover, then press it again to play.
                            .onTapGesture { if selected { handle(.play) } else { select(offset) } }
                            .accessibilityElement()
                            .accessibilityLabel(item.title)
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.vertical, 24).padding(.horizontal, 12)
            }
            .scrollIndicators(.never)
            .frame(height: 248)   // a cover and its padding; a lazy stack does not size the row by itself
            .onChange(of: position) { if let game { proxy.scrollTo(game.id, anchor: .center) } }
            .onChange(of: current?.id) { if let game { proxy.scrollTo(game.id, anchor: .leading) } }
        }
    }

    /// What to press, shown with the connected controller's own button symbols, or the keys when there is none.
    private var hints: some View {
        HStack(spacing: 26) {
            if let pad = ControllerInput.shared.glyphs {
                hint([pad.play], "Play"); hint([pad.favourite], "Favourite")
                hint([pad.previousShelf, pad.nextShelf], "Shelf"); hint([pad.back], "Leave")
            } else {
                hint(["arrow.left", "arrow.right"], "Browse"); hint(["arrow.up", "arrow.down"], "Shelf")
                hint(["return"], "Play"); hint(["space"], "Favourite"); hint(["escape"], "Leave")
            }
        }
        .font(.title3)
        .foregroundStyle(.secondary)
    }

    private func hint(_ symbols: [String], _ label: String) -> some View {
        HStack(spacing: 6) {
            ForEach(symbols, id: \.self) { Image(systemName: $0).symbolVariant(.fill).foregroundStyle(.primary) }
            Text(label)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// The SF Symbols a connected controller uses for its own buttons (A is a cross on a DualSense).
struct ControllerGlyphs: Equatable {
    var play = "a.circle", back = "b.circle", favourite = "y.circle"
    var previousShelf = "lb.button.roundedbottom.horizontal", nextShelf = "rb.button.roundedbottom.horizontal"
}

extension Notification.Name {
    static let couchInput = Notification.Name("MnemeCouchInput")
}

/// Turns game controller buttons into `CouchInput` notifications. The Menu button opens and closes
/// couch mode from anywhere in the app; the other buttons act only while it is open.
@MainActor @Observable
final class ControllerInput {
    static let shared = ControllerInput()
    /// Button symbols of the connected controller; nil when there is none, so hints show keys instead.
    private(set) var glyphs: ControllerGlyphs?
    @ObservationIgnored private var lastStickMove = Date.distantPast

    func start() {
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // Read the current list rather than send the notification's controller across actors.
                MainActor.assumeIsolated { self.refresh() }
            }
        }
        refresh()
    }

    private func refresh() {
        let pads = GCController.controllers()
        pads.forEach(attach)
        glyphs = pads.compactMap(\.extendedGamepad).first.map { pad in
            var symbols = ControllerGlyphs()
            symbols.play = pad.buttonA.sfSymbolsName ?? symbols.play
            symbols.back = pad.buttonB.sfSymbolsName ?? symbols.back
            symbols.favourite = pad.buttonY.sfSymbolsName ?? symbols.favourite
            symbols.previousShelf = pad.leftShoulder.sfSymbolsName ?? symbols.previousShelf
            symbols.nextShelf = pad.rightShoulder.sfSymbolsName ?? symbols.nextShelf
            return symbols
        }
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
        on(pad.leftShoulder, .up); on(pad.rightShoulder, .down)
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
