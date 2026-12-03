import AppKit
import SwiftUI

enum SortOrder: String, CaseIterable, Identifiable {
    case name = "Name", year = "Release Date", lastPlayed = "Last Played", playTime = "Play Time"
    var id: String { rawValue }
}

/// Content layer: a featured banner and the covers. The glass layer is the toolbar, the sidebar
/// and the filter bar pinned to the bottom; covers scroll beneath them.
struct LibraryGrid: View {
    let games: [GameItem]
    let model: LibraryModel
    var showsFeatured = false
    @State var sort: SortOrder = .name

    @State private var tile: Double = 180
    @State private var genre: String?
    @State private var removing: GameItem?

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
                                    .font(.caption).foregroundStyle(.secondary)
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
        // A custom bar in the safe area gets the system scroll edge effect behind it.
        .safeAreaBar(edge: .bottom) { filterBar }
        .confirmationDialog(
            "Remove \(removing?.title ?? "this game") from your library?",
            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from Library", role: .destructive) { if let removing { model.remove(removing) } }
        } message: {
            Text("The app or file itself is not deleted. Your edits and launch history for it are.")
        }
        .animation(.smooth, value: genre)
        .animation(.smooth, value: tile)
        .navigationSubtitle("\(shown.count) \(shown.count == 1 ? "game" : "games")")
        .toolbar {
            ToolbarItem {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort by", selection: $sort) {
                        ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func menu(for game: GameItem) -> some View {
        Button("Play", systemImage: "play") { Task { await model.play(game) } }
        Button(game.favourite ? "Remove from Favourites" : "Add to Favourites",
               systemImage: game.favourite ? "heart.slash" : "heart") { model.toggleFavourite(game) }
        StatusMenu(game: game, model: model)
        CollectionMenu(game: game, model: model)
        if game.isFile {
            Button("Show in Finder", systemImage: "folder") { game.reveal() }
        }
        Divider()
        Button("Remove from Library…", systemImage: "trash", role: .destructive) { removing = game }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            // Chips get their own glass container, clipped to the bar: glass in a shared container
            // is drawn outside a scroll view's bounds.
            GlassEffectContainer(spacing: 12) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        GlassChip(title: "All", selected: genre == nil) { genre = nil }
                        ForEach(genres, id: \.self) { name in
                            GlassChip(title: name, selected: genre == name) { genre = genre == name ? nil : name }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            }
            .clipShape(.rect(cornerRadius: 22))
            HStack(spacing: 8) {
                Image(systemName: "square.grid.3x3").imageScale(.small).accessibilityHidden(true)
                Slider(value: $tile, in: 140...280).frame(width: 110).labelsHidden()
                    .accessibilityLabel("Cover size")
                Image(systemName: "square.grid.2x2").imageScale(.small).accessibilityHidden(true)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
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
                        Text(game.favourite ? "From your favourites" : "In your library")
                            .font(.subheadline.weight(.semibold)).textCase(.uppercase).opacity(0.8)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Fixed 3:4 frame first, art second: boxart of any proportion cannot change the row height.
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { CoverArt(game: game).opacity(game.missing ? 0.45 : 1) }
                .overlay { if let pointer { PointerLight(at: pointer) } }
                .overlay(alignment: .bottomLeading) {
                    if game.missing {
                        Label("Missing", systemImage: "questionmark.folder")
                            .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                            .glassEffect(.regular, in: .capsule).padding(8)
                            .help("Not found at \(game.path). Move it back, connect its disk, or remove it.")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // A favourite stays visible as a filled heart; an empty one appears on hover.
                    if game.favourite || pointer != nil {
                        Button(action: onFavourite) {
                            Image(systemName: game.favourite ? "heart.fill" : "heart")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(game.favourite ? Color.pink : Color.white)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .padding(10)
                        .accessibilityLabel(game.favourite ? "Remove from favourites" : "Add to favourites")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .clipShape(.rect(cornerRadius: 16))
                .shadow(color: .black.opacity(pointer == nil ? 0.25 : 0.45), radius: pointer == nil ? 8 : 20,
                        y: pointer == nil ? 4 : 12)
                .scaleEffect(pointer == nil ? 1 : 1.04)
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
        .animation(.smooth(duration: 0.22), value: pointer == nil)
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
                Image(nsImage: NSWorkspace.shared.icon(forFile: game.path))
                    .resizable().scaledToFit()
                    .padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 64)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                    .frame(maxHeight: .infinity, alignment: .top)
                Text(game.title)
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .padding(14)
                    .shadow(radius: 3)
            }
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
