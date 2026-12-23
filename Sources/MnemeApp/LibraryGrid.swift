import AppKit
import MnemeCore
import SwiftUI

enum SortOrder: String, CaseIterable, Identifiable {
    case name = "Name", year = "Release Date", lastPlayed = "Last Played", playTime = "Play Time"
    var id: String { rawValue }
}

/// What the open list shows and in which order. The list publishes it so the View menu has the same
/// Sort and Filter as the toolbar.
struct LibraryViewOptions {
    let sort: Binding<SortOrder>
    let genre: Binding<String?>
    let genres: [String]
}

extension FocusedValues {
    @Entry var libraryView: LibraryViewOptions?
}

struct SortPicker: View {
    @Binding var sort: SortOrder
    var body: some View {
        Picker("Sort By", selection: $sort) {
            ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

struct GenrePicker: View {
    @Binding var genre: String?
    let genres: [String]
    var body: some View {
        Picker("Genre", selection: $genre) {
            Text("All Genres").tag(String?.none)
            ForEach(genres, id: \.self) { Text($0).tag(String?.some($0)) }
        }
        .pickerStyle(.inline)
    }
}

/// Cover width in the grid, kept between launches. View > Zoom In and Zoom Out change it.
enum CoverSize {
    static let key = "coverSize"
    static let range = 140.0...280.0
    static let standard = 180.0
    static let step = 20.0
}

/// Content layer: a featured banner and the covers. The glass layer is the toolbar and the sidebar;
/// covers scroll beneath the toolbar.
struct LibraryGrid: View {
    let games: [GameItem]
    let model: LibraryModel
    let showsFeatured: Bool
    @AppStorage private var sort: SortOrder

    @AppStorage(CoverSize.key) private var tile = CoverSize.standard
    @State private var genre: String?
    @State private var removing: GameItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `sortKey` names the list, so each one keeps the order it was given; `sort` is its order until then.
    init(games: [GameItem], model: LibraryModel, showsFeatured: Bool, sortKey: String, sort: SortOrder) {
        self.games = games
        self.model = model
        self.showsFeatured = showsFeatured
        _sort = AppStorage(wrappedValue: sort, "sort." + sortKey)
    }

    private var genres: [String] { Array(Set(games.flatMap(\.genres))).sorted() }

    private var shown: [GameItem] {
        let filtered = games.filter { genre == nil || $0.genres.contains(genre!) }
        switch sort {
        case .name: return filtered   // library.db already sorts by title, ignoring case
        case .year: return filtered.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .lastPlayed: return filtered.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        case .playTime: return filtered.sorted { $0.playTime > $1.playTime }
        }
    }

    /// A favourite with wide art first, then any game with wide art.
    private var featured: GameItem? {
        guard showsFeatured, genre == nil else { return nil }
        let withArt = games.filter { $0.heroURL != nil }.sorted { $0.title < $1.title }
        return withArt.first(where: \.favourite) ?? withArt.first
    }

    /// Games started in the last two weeks, most recent first.
    private var continuing: [GameItem] {
        let since = Date().addingTimeInterval(-14 * 86_400)
        return games.filter { ($0.lastPlayed ?? .distantPast) > since }
            .sorted { $0.lastPlayed! > $1.lastPlayed! }.prefix(8).map { $0 }
    }

    private var continueRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue Playing").font(.title3.bold()).padding(.horizontal, 24)
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    ForEach(continuing) { game in
                        NavigationLink(value: game.id) {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverCard(game: game) { model.toggleFavourite(game) }
                                Text(game.weekTime > 0 ? "\(PlayTime.text(game.weekTime)) this week"
                                                       : "Played \(game.lastPlayed!.formatted(.relative(presentation: .named)))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(width: 130)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: game) }
                    }
                }
                .padding(.horizontal, 24)
            }
            .scrollIndicators(.never)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let featured { FeaturedBanner(game: featured, model: model) }
                if showsFeatured, genre == nil, !continuing.isEmpty { continueRow }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tile, maximum: tile * 1.4), spacing: 24)],
                          spacing: 28) {
                    ForEach(shown) { game in
                        NavigationLink(value: game.id) {
                            CoverCard(game: game) { model.toggleFavourite(game) }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: game) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, featured == nil ? 24 : 0)
            }
            .padding(.bottom, 24)
        }
        // The banner runs under the toolbar like a game page's hero; plain grids keep the safe area.
        .ignoresSafeArea(edges: featured == nil ? [] : .top)
        .background(
            LinearGradient(colors: [(featured?.colors[1] ?? .clear).opacity(0.3), .clear],
                           startPoint: .top, endPoint: .center)
                .ignoresSafeArea())
        .confirmRemoval(of: $removing, model: model)
        .animation(reduceMotion ? nil : .smooth, value: genre)
        .animation(reduceMotion ? nil : .smooth, value: tile)
        // An active filter is named next to the count, so the shorter list explains itself.
        .navigationSubtitle((genre.map { "\($0) · " } ?? "") + "\(shown.count) \(shown.count == 1 ? "game" : "games")")
        .toolbar {
            // One group: both change what this list shows. The same two are in the View menu.
            ToolbarItemGroup {
                Menu("Sort", systemImage: "arrow.up.arrow.down") { SortPicker(sort: $sort) }
                    .help("Sort").accessibilityLabel("Sort")   // without it VoiceOver reads the arrow image's name
                Menu("Filter by Genre", systemImage: "line.3.horizontal.decrease") {
                    GenrePicker(genre: $genre, genres: genres)
                }
                .help(genre.map { "Showing \($0)" } ?? "Filter by Genre").accessibilityLabel("Filter by Genre")
                .disabled(genres.isEmpty)
            }
        }
        .focusedSceneValue(\.libraryView, LibraryViewOptions(sort: $sort, genre: $genre, genres: genres))
    }

    private func menu(for game: GameItem) -> some View {
        GameMenuItems(game: game, model: model) { removing = game }
    }
}

/// The library's front page: one game's wide art, edge to edge and mirrored under the sidebar.
private struct FeaturedBanner: View {
    let game: GameItem
    let model: LibraryModel

    var body: some View {
        HeroArt(game: game, height: 340)
            .backgroundExtensionEffect()
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(game.favourite ? "From Your Favourites" : "In Your Library")
                            .font(.subheadline.weight(.semibold)).opacity(0.85)
                        Text(game.title).font(.system(size: 40, weight: .heavy, design: .rounded)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 2)
                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button { Task { await model.play(game) } } label: {
                                Label("Play", systemImage: "play.fill").padding(.horizontal, 8)
                            }
                            .buttonStyle(.glassProminent)
                            NavigationLink(value: game.id) { Text("Details").padding(.horizontal, 8) }
                                .buttonStyle(.glass)
                        }
                        .controlSize(.large)
                    }
                }
                .padding(.horizontal, 28).padding(.bottom, 24)
            }
    }
}

struct CoverCard: View {
    let game: GameItem
    let onFavourite: () -> Void
    @State private var pointer: CGPoint?
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Fixed 3:4 frame first, art second: boxart of any proportion cannot change the row height.
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { CoverArt(game: game).opacity(game.missing ? 0.45 : 1) }
                .overlay { if let pointer { PointerLight(at: pointer) } }
                .overlay(alignment: .bottomLeading) {
                    if game.missing {
                        Label(game.isFile ? "Missing" : "Not Installed", systemImage: game.isFile ? "questionmark.folder" : "arrow.down.circle")
                            // A badge is information, so it gets a standard material, not glass.
                            .font(.subheadline.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.regularMaterial, in: .capsule).padding(8)
                            .help(game.missingHint)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // Under the pointer: a glass button, the one control on the cover. Otherwise a favourite
                    // is marked with a plain heart, so a shelf of favourites is not a shelf of glass.
                    if pointer != nil {
                        Button(action: onFavourite) {
                            Image(systemName: game.favourite ? "heart.fill" : "heart")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(game.favourite ? Color.pink : Color.white)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .padding(10)
                        .help(game.favourite ? "Remove from Favourites" : "Add to Favourites")
                        .accessibilityLabel(game.favourite ? "Remove from favourites" : "Add to favourites")
                        .transition(.opacity)
                    } else if game.favourite {
                        Image(systemName: "heart.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(.pink)
                            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                            .padding(18)
                            .accessibilityLabel("Favourite")
                    }
                }
                .clipShape(.rect(cornerRadius: 16))
                .shadow(color: .black.opacity(pointer == nil ? 0.25 : 0.45), radius: pointer == nil ? 8 : 20,
                        y: pointer == nil ? 4 : 12)
                .scaleEffect(pointer == nil || reduceMotion ? 1 : 1.04)
                .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        pointer = CGPoint(x: location.x / max(size.width, 1), y: location.y / max(size.height, 1))
                    case .ended:
                        pointer = nil
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(game.title).font(.headline).lineLimit(1)
                Text(detailLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(.rect)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: pointer == nil)
        .accessibilityElement(children: .combine)
    }

    private var detailLine: String {
        // Mac is the default, so only other platforms are named.
        let platform = game.platform == nil ? nil : game.platformName
        let details: [String?] = game.matched ? [game.year.map(String.init), game.genres.first] : ["No catalog match"]
        return ([platform] + details).compactMap { $0 }.joined(separator: " · ")
    }
}

/// Soft light under the pointer while a cover is hovered.
private struct PointerLight: View {
    let at: CGPoint

    var body: some View {
        RadialGradient(colors: [.white.opacity(0.28), .clear], center: UnitPoint(x: at.x, y: at.y),
                       startRadius: 0, endRadius: 140)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }
}

/// Box art when the catalog has it; otherwise a gradient with the app's own icon.
struct CoverArt: View {
    let game: GameItem

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: game.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            if let cover = game.coverURL {
                AsyncImage(url: cover) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            } else {
                GameIcon(game: game)
                    .padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 64)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                    .frame(maxHeight: .infinity, alignment: .top)
                Text(game.title)
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .padding(14)
                    .shadow(radius: 3)
                    .accessibilityHidden(true)   // the title is read from the line below the cover
            }
        }
    }
}

/// Stands in for missing art: the file's own icon, or the platform's symbol for a game that is not a file.
struct GameIcon: View {
    let game: GameItem

    var body: some View {
        if game.isFile {
            Image(nsImage: NSWorkspace.shared.icon(forFile: game.path)).resizable().scaledToFit()
        } else {
            Image(systemName: game.kind == .stream ? GamePlatform.symbol(game.platform) : "gamecontroller")
                .resizable().scaledToFit().foregroundStyle(.white.opacity(0.85))
        }
    }
}

enum PlayTime {
    /// "45 min", "3 h 20 min".
    static func text(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(max(minutes, 1)) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
