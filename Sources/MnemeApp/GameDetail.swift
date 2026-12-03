import AppKit
import MnemeCore
import SwiftUI

/// Content layer: the hero art runs edge to edge, under the toolbar and (mirrored) under the
/// sidebar. The glass layer is the toolbar plus one control on the art: Play.
struct GameDetail: View {
    let game: GameItem
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var changingArt = false
    @State private var editing = false
    @State private var confirmRemove = false
    @State private var suggestions: [MatchCandidate] = []

    private let heroHeight: CGFloat = 420

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero
                stats
                if !game.genres.isEmpty { tags }
                if !suggestions.isEmpty { possibleMatches }
                about
                location
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .background(
            LinearGradient(colors: [game.colors[1].opacity(0.35), .clear], startPoint: .top, endPoint: .center)
                .ignoresSafeArea())
        .navigationTitle(game.title)
        .toolbar {
            // One group: both act on this game. The system draws the shared glass.
            ToolbarItemGroup {
                Button(game.favourite ? "Remove from Favourites" : "Add to Favourites",
                       systemImage: game.favourite ? "heart.fill" : "heart") { model.toggleFavourite(game) }
                    .tint(game.favourite ? .pink : nil)
                Menu("More", systemImage: "ellipsis") {
                    Button("Edit Details…", systemImage: "pencil") { editing = true }
                    Button("Change Art…", systemImage: "photo") { changingArt = true }
                    StatusMenu(game: game, model: model)
                    CollectionMenu(game: game, model: model)
                    Divider()
                    Button("Reset Edits", systemImage: "arrow.uturn.backward") { model.resetEdits(game) }
                        .disabled(!game.edited)
                    Divider()
                    Button("Match Again", systemImage: "arrow.triangle.2.circlepath") { Task { await model.rematch(game) } }
                    Button("Change Game…", systemImage: "magnifyingglass") { picking = true }
                    Button("Remove Match", systemImage: "xmark.circle") { model.removeMatch(game) }
                        .disabled(!game.matched)
                    Divider()
                    if game.isFile {
                        Button("Show in Finder", systemImage: "folder") { game.reveal() }
                    }
                    Button("Remove from Library…", systemImage: "trash", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .focusedSceneValue(\.gameActions, model.couchMode ? nil : GameActions(
            favourite: game.favourite,
            play: { Task { await model.play(game) } },
            toggleFavourite: { model.toggleFavourite(game) },
            edit: { editing = true }, changeGame: { picking = true }, remove: { confirmRemove = true }))
        // Reloads when the match changes, so the list goes away once a game is picked.
        .task(id: "\(game.id)-\(game.matched)") { suggestions = game.matched ? [] : model.suggestions(for: game) }
        .sheet(isPresented: $picking) { MatchPicker(game: game, model: model) }
        .sheet(isPresented: $changingArt) { ArtPicker(game: game, model: model) }
        .sheet(isPresented: $editing) { EditSheet(game: game, model: model) }
        .confirmationDialog("Remove \(game.title) from your library?", isPresented: $confirmRemove,
                            titleVisibility: .visible) {
            Button("Remove from Library", role: .destructive) { dismiss(); model.remove(game) }
        } message: {
            Text("The app or file itself is not deleted. Your edits and launch history for it are.")
        }
    }

    // MARK: Hero

    private var hero: some View {
        HeroArt(game: game, height: heroHeight)
            // Only the art extends under the sidebar; overlays added after it stay in place.
            .backgroundExtensionEffect()
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 22) {
                    CoverThumb(game: game)
                        // Drop an image on the cover to use it.
                        .dropDestination(for: URL.self) { urls, _ in
                            guard let url = urls.first, let data = try? Data(contentsOf: url), NSImage(data: data) != nil
                            else { return false }
                            model.setArt(data, ext: url.pathExtension, kind: .cover, game)
                            return true
                        }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(game.title)
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .lineLimit(2).minimumScaleFactor(0.6)
                        Text(subtitle).font(.title3.weight(.medium)).opacity(0.85)
                        if let status = game.status {
                            Label(statusText(status), systemImage: status.symbol)
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .glassEffect(.regular, in: .capsule)
                        }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 2)
                    Spacer(minLength: 16)
                    // The page's one primary action: tinted glass, nothing else on the art is tinted.
                    Button { Task { await model.play(game) } } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.title3.weight(.semibold)).padding(.horizontal, 14)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                }
                .padding(.horizontal, 28).padding(.bottom, 26)
            }
    }

    private func statusText(_ status: GameStatus) -> String {
        guard let date = game.statusDate else { return status.name }
        let when = date.formatted(date: .abbreviated, time: .omitted)
        return status == .finished ? "Finished \(when)" : "\(status.name) since \(when)"
    }

    private var subtitle: String {
        [game.platform == nil ? nil : game.platformName, game.year.map(String.init), game.developer]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Content layer

    private var stats: some View {
        HStack(spacing: 14) {
            StatTile(symbol: "calendar", label: "Released", value: game.year.map(String.init) ?? "Unknown")
            StatTile(symbol: "hammer", label: "Developer", value: game.developer ?? "Unknown")
            StatTile(symbol: "clock", label: "Last Played",
                     value: game.lastPlayed?.formatted(.relative(presentation: .named)) ?? "Never")
            StatTile(symbol: "hourglass", label: "Play Time",
                     value: game.playTime > 0 ? PlayTime.text(game.playTime) : "None yet")
            StatTile(symbol: game.matched ? "checkmark.seal" : "questionmark.circle", label: "Catalog",
                     value: game.matched ? (game.edited ? "Matched, edited" : "Matched") : "No match")
        }
        .padding(.horizontal, 28)
    }

    /// Genres are information here, not controls, so they get no glass.
    private var tags: some View {
        HStack(spacing: 8) {
            ForEach(game.genres, id: \.self) { genre in
                Text(genre)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
        .padding(.horizontal, 28)
    }

    /// Possible Matches from Steam and TheGamesDB: shown, never applied without a click.
    private var possibleMatches: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Possible Matches").font(.title2.bold())
            Text("No exact match was found. These titles are close.").foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(suggestions) { candidate in
                    HStack(spacing: 14) {
                        AsyncImage(url: candidate.coverURL) { phase in
                            if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
                        }
                        .frame(width: 42, height: 56)
                        .clipShape(.rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.title).font(.headline)
                            Text([candidate.platform, candidate.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use This") { Task { await model.choose(candidate, for: game) } }
                    }
                    .padding(.vertical, 8)
                    if candidate.id != suggestions.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
        }
        .padding(.horizontal, 28)
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("About").font(.title2.bold())
            if game.summary.isEmpty {
                Text(game.matched ? "No description." : "No catalog match yet. Use More > Change Game… to pick one.")
                    .foregroundStyle(.secondary)
            } else {
                Text(game.summary).foregroundStyle(.secondary).frame(maxWidth: 680, alignment: .leading)
            }
        }
        .padding(.horizontal, 28)
    }

    /// Where the game lives and what starts it: a file, a ROM and its emulator, or a Sunshine host.
    private var location: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(game.kind == "stream" ? "Streaming" : game.kind == "steam" ? "Steam" : game.kind == "heroic" ? "Heroic" : "Location")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 14) {
                if game.kind == "stream", let host = model.host(for: game.platform) {
                    let online = model.hostOnline[host.platform]
                    HStack {
                        Label(online == true ? "\(host.name) is up" : online == false ? "\(host.name) is asleep or off" : "Checking \(host.name)…",
                              systemImage: "power")
                            .foregroundStyle(online == true ? Color.green : Color.secondary)
                        Spacer()
                        if online == false, host.mac != nil {
                            Button("Wake \(host.name)", systemImage: "power") { model.wake(host) }
                        }
                    }
                    Divider()
                }
                if game.kind == "stream" {
                    if model.installed.moonlightEnhanced != nil {
                        Label("Streams from \(game.platformName) with Moonlight Enhanced", systemImage: "play.tv")
                        Text(model.installed.opensScheme("moonlight-enhanced")
                             ? "Play starts it in Moonlight Enhanced."
                             : "Play opens Moonlight Enhanced and copies the title for its search field.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if model.installed.moonlightQt != nil {
                        Label("Streams from \(game.platformName) with Moonlight", systemImage: "play.tv")
                    } else {
                        Label("Streams from \(game.platformName)", systemImage: "play.tv")
                        Text("Install Moonlight Enhanced or Moonlight and pair it with \(game.platformName) to play.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if game.kind == "heroic" {
                    Label(game.path.contains("/gog/") ? "Installed from GOG with Heroic" : "Installed from Epic with Heroic",
                          systemImage: "arrow.down.app")
                    Text("Play asks Heroic to start it. Play time is not counted for these.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if game.kind == "steam" {
                    Label("Installed with Steam", systemImage: "arrow.down.app")
                    Text("Play asks Steam to start it, with the Steam overlay and cloud saves. Play time is not counted for these.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    if game.missing {
                        Label("Not found here. Move it back or connect its disk; a move on the same disk is followed by itself.",
                              systemImage: "questionmark.folder")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    HStack {
                        Text(game.path).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Button("Show in Finder", systemImage: "folder") { game.reveal() }
                    }
                }
                if game.kind == "rom" { Divider(); romSystem }
            }
            .padding(16)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
        }
        .padding(.horizontal, 28)
    }

    /// A ROM needs a system (to match and to pick an emulator) and an emulator for that system.
    @ViewBuilder private var romSystem: some View {
        let system = game.platform.flatMap(GamePlatform.named)
        Picker("System", selection: Binding(get: { system }, set: { if let new = $0 { model.setPlatform(new, for: game) } })) {
            if system == nil { Text("Choose…").tag(GamePlatform?.none) }
            ForEach(GamePlatform.all) { Text($0.name).tag(Optional($0)) }
        }
        if let system {
            let current = model.emulator(for: system)
            Picker("Emulator", selection: Binding(get: { current }, set: { if let new = $0 { model.setEmulator(new, for: system) } })) {
                if current == nil { Text("None installed").tag(Emulator?.none) }
                ForEach(system.emulators, id: \.self) { emulator in
                    let ready = model.installed.isAvailable(emulator)
                    Text(ready ? emulator.name : "\(emulator.name), not installed").tag(Optional(emulator))
                        .selectionDisabled(!ready)
                }
            }
            Text("Used for every \(system.name) game.").font(.caption).foregroundStyle(.secondary)
        }
    }

}

/// Wide art for a game page or the featured banner: the hero image, else the cover filled and
/// blurred, else the title colours. A dark scrim at the bottom keeps white text legible.
struct HeroArt: View {
    let game: GameItem
    let height: CGFloat

    var body: some View {
        // Fixed frame first, art as an overlay: a wide image cannot widen the page.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                ZStack {
                    LinearGradient(colors: game.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let url = game.heroURL ?? game.coverURL {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                                    .blur(radius: game.heroURL == nil ? 40 : 0)
                            }
                        }
                    }
                    LinearGradient(stops: [.init(color: .clear, location: 0.35),
                                           .init(color: .black.opacity(0.7), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .clipped()
    }
}

private struct CoverThumb: View {
    let game: GameItem

    var body: some View {
        Group {
            if let cover = game.coverURL {
                AsyncImage(url: cover) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.black.opacity(0.2) }
                }
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: game.path)).resizable().scaledToFit().padding(12)
            }
        }
        .frame(width: 138, height: 184)
        .clipShape(.rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
    }
}

private struct StatTile: View {
    let symbol: String
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).lineLimit(1)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}
