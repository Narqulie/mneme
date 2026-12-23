import MnemeCore
import SwiftUI

/// Local edits. A field you change is stored as an override and survives Match Again; Change Game… clears it.
/// Clearing a field returns it to the catalog value.
struct EditSheet: View {
    let game: GameItem
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var developer: String
    @State private var year: String
    @State private var genres: String
    @State private var summary: String

    init(game: GameItem, model: LibraryModel) {
        self.game = game
        self.model = model
        _title = State(initialValue: game.title)
        _developer = State(initialValue: game.developer ?? "")
        _year = State(initialValue: game.year.map(String.init) ?? "")
        _genres = State(initialValue: game.genres.joined(separator: ", "))
        _summary = State(initialValue: game.summary)
    }

    private var yearValid: Bool { year.isEmpty || (Int(year).map { (1950...2100).contains($0) } ?? false) }

    private var canSave: Bool { yearValid && !title.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $title)
                TextField("Developer", text: $developer)
                TextField("Year", text: $year, prompt: Text("e.g. 2020"))
                if !yearValid { Text("Enter a year between 1950 and 2100.").font(.subheadline).foregroundStyle(.red) }
                TextField("Genres", text: $genres, prompt: Text("Comma separated"))
            } header: { Text("Details") }
            Section {
                TextEditor(text: $summary).frame(minHeight: 130).font(.body)
            } header: { Text("Description") } footer: {
                Text("Clear a field to go back to the catalog value.")
            }
        }
        .formStyle(.grouped)
        .onSubmit { if canSave { save() } }   // Return in a field does not reach the Save button by itself
        // System sheet buttons: macOS places Cancel and the default action.
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(!canSave)
            }
        }
        .frame(width: 500, height: 540)
    }

    private func save() {
        // Compare with what is shown now; an unchanged field is left as it is.
        func change(_ field: EditableField, _ new: String, _ old: String) -> (EditableField, String?)? {
            let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != old.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return (field, trimmed.isEmpty ? nil : trimmed)
        }
        let changes = [
            change(.title, title, game.title),
            change(.developer, developer, game.developer ?? ""),
            change(.year, year, game.year.map(String.init) ?? ""),
            change(.genres, genres, game.genres.joined(separator: ", ")),
            change(.summary, summary, game.summary),
        ].compactMap { $0 }
        if !changes.isEmpty { model.saveEdits(Dictionary(uniqueKeysWithValues: changes), for: game) }
        dismiss()
    }
}
