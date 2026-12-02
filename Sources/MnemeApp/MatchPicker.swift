import MnemeCore
import SwiftUI

/// Change Game…: search by hand and pick the right listing. Mac and streamed games search Steam and
/// TheGamesDB, ROMs TheGamesDB only. A TheGamesDB search uses the monthly allowance, so it runs on Return.
struct MatchPicker: View {
    let game: GameItem
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var query: String
    @State private var results: [MatchCandidate] = []
    @State private var searching = false
    @State private var searched = false
    @State private var error: String?

    init(game: GameItem, model: LibraryModel) {
        self.game = game
        self.model = model
        _query = State(initialValue: game.title)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Game title", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || searching)
            }
            .padding(16)

            Group {
                if searching {
                    ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if searched && results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if !searched {
                    ContentUnavailableView("Press Return to search", systemImage: "magnifyingglass",
                                           description: Text(GamePlatform.isDesktop(game.platform)
                                               ? "Searches Steam and, with a key, TheGamesDB."
                                               : "Uses one of your monthly TheGamesDB lookups."))
                } else {
                    List(results) { candidate in
                        Button { Task { await pick(candidate) } } label: { CandidateRow(candidate: candidate) }
                            .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .frame(width: 560, height: 520)
    }

    private func search() async {
        searching = true
        error = nil
        defer { searching = false; searched = true }
        do { results = try await model.candidates(for: query, platform: game.platform) } catch { self.error = error.localizedDescription }
    }

    private func pick(_ candidate: MatchCandidate) async {
        dismiss()
        await model.choose(candidate, for: game)
    }
}

private struct CandidateRow: View {
    let candidate: MatchCandidate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: candidate.coverURL) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
            }
            .frame(width: 54, height: 72)
            .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.title).font(.headline)
                Text([candidate.platform, candidate.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let overview = candidate.overview, !overview.isEmpty {
                    Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
