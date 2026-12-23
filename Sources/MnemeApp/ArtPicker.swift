import MnemeCore
import SwiftUI
import UniformTypeIdentifiers

/// Change Art…: a file of your own, or a cover or hero from SteamGridDB.
struct ArtPicker: View {
    let game: GameItem
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: ArtKind = .cover
    @State private var query: String
    @State private var games: [SGDBGame] = []
    @State private var chosen: SGDBGame?
    @State private var images: [SGDBImage] = []
    @State private var busy = false
    @State private var searched = false
    @State private var error: String?
    @State private var importing = false

    private let client: SteamGridDBClient?

    init(game: GameItem, model: LibraryModel) {
        self.game = game
        self.model = model
        _query = State(initialValue: game.title)
        client = Keychain.steamGridKey().map { SteamGridDBClient(key: $0) }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker("Art", selection: $kind) {
                    ForEach(ArtKind.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Choose File…", systemImage: "photo") { importing = true }
                if game.customArt {
                    Button("Use Catalog Art", systemImage: "arrow.uturn.backward") { model.clearArt(game); dismiss() }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if client == nil {
                ContentUnavailableView("Drop an image here or choose a file", systemImage: "photo.on.rectangle",
                    description: Text("With a free SteamGridDB key in Settings you can also pick from community covers and banners."))
                    .frame(maxHeight: .infinity)
            } else {
                HStack {
                    TextField("Game title", text: $query).textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await search() } }
                    Button("Search") { Task { await search() } }.disabled(query.isEmpty || busy)
                }
                results.frame(maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(width: 720, height: 560)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            useFile(url)
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { useFile(url) }
        }
        .onChange(of: kind) { if let chosen { Task { await load(chosen) } } }
    }

    @ViewBuilder private var results: some View {
        if busy {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if chosen == nil, games.isEmpty, searched {
            ContentUnavailableView.search(text: query)
        } else if chosen == nil, games.isEmpty {
            ContentUnavailableView("Press Return to search SteamGridDB", systemImage: "magnifyingglass")
        } else if chosen == nil {
            List(games) { item in
                Button { Task { await load(item) } } label: {
                    HStack { Text(item.name).font(.headline); if let year = item.year { Text(String(year)).foregroundStyle(.secondary) } }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
        } else {
            VStack(alignment: .leading) {
                Button("Other games", systemImage: "chevron.left") { chosen = nil; images = [] }.buttonStyle(.borderless)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: kind == .cover ? 120 : 300), spacing: 12)], spacing: 12) {
                        ForEach(images) { image in
                            Button { Task { await apply(image) } } label: {
                                AsyncImage(url: image.thumb) { phase in
                                    if let picture = phase.image { picture.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
                                }
                                .aspectRatio(kind == .cover ? 2.0 / 3.0 : 1920.0 / 620.0, contentMode: .fit)
                                .clipShape(.rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if images.isEmpty { Text("No \(kind.name.lowercased()) images for this game.").foregroundStyle(.secondary) }
            }
        }
    }

    private func useFile(_ url: URL) {
        Task {
            if await model.setArt(from: url, kind: kind, game) { dismiss() } else { error = "That is not an image file." }
        }
    }

    private func search() async {
        guard let client else { return }
        busy = true; error = nil; chosen = nil
        defer { busy = false }
        games = []; searched = false
        do { games = try await client.search(query); searched = true } catch { self.error = error.localizedDescription }
    }

    private func load(_ item: SGDBGame) async {
        guard let client else { return }
        let wanted = kind
        busy = true; error = nil; chosen = item; images = []
        do {
            let found = try await client.images(wanted, gameID: item.id)
            guard wanted == kind else { return }   // switched meanwhile; the newer request shows its own
            images = found
        } catch {
            guard wanted == kind else { return }
            self.error = error.localizedDescription
        }
        busy = false
    }

    private func apply(_ image: SGDBImage) async {
        guard let client else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await client.download(image.url)
            guard NSImage(data: data) != nil else { error = "SteamGridDB sent something that is not an image."; return }
            model.setArt(data, ext: image.url.pathExtension, kind: kind, game)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
