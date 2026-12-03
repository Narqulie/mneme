import MnemeCore
import SwiftUI

/// Two panes in the standard settings toolbar; the window is titled after the open one, and the
/// pane shown last opens again.
struct SettingsView: View {
    let model: LibraryModel
    @AppStorage("settingsPane") private var pane = "library"

    var body: some View {
        TabView(selection: $pane) {
            Tab("Library", systemImage: "books.vertical", value: "library") { LibrarySettings(model: model) }
            Tab("Catalogs", systemImage: "key", value: "catalogs") { CatalogSettings(model: model) }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LibrarySettings: View {
    let model: LibraryModel
    @State private var choosingFolder = false

    var body: some View {
        Form {
            Section {
                ForEach(model.watched, id: \.self) { path in
                    HStack {
                        Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        Spacer()
                        Button("Stop Watching", systemImage: "minus.circle") { model.setWatched(false, URL(fileURLWithPath: path)) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Stop Watching")
                    }
                }
                Button("Watch a Folder…") { choosingFolder = true }
            } header: {
                Text("Watched Folders")
            } footer: {
                Text("New games in these folders are added when Mneme starts or comes to the front. Removing a game from the library keeps it out.")
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.setWatched(true, url) }
        }
    }
}

private struct CatalogSettings: View {
    let model: LibraryModel

    var body: some View {
        Form {
            KeySection(name: "TheGamesDB", service: Keychain.tgdbService, current: Keychain.tgdbKey,
                       footer: "Mac and streamed games get covers and details from the Steam store, which needs no key. ROMs, and games Steam does not list, use thegamesdb.net. Its free key allows about 1,000 requests a month; each game is looked up once, which takes two or three.") {
                Task { await model.syncMetadata(newKey: true) }
                return "Saved. Matching your games now; ⇧⌘R retries the ones not found."
            }
            KeySection(name: "SteamGridDB", service: Keychain.steamGridService, current: Keychain.steamGridKey,
                       footer: "Optional. With a free key from steamgriddb.com (Preferences > API), Change Art… can search community covers and banners. Only the title you search for is sent.") {
                "Saved. Change Art… can search SteamGridDB now."
            }
        }
        .formStyle(.grouped)
    }
}

/// An API key kept in the Keychain: paste, save, remove. `saved` runs after a save and returns the message to show.
private struct KeySection: View {
    let name: String
    let service: String
    /// The key in use: the environment override in development, else the Keychain item.
    let current: () -> String?
    let footer: String
    let saved: () -> String
    @State private var key = ""
    @State private var stored = false
    @State private var message: String?

    var body: some View {
        Section {
            SecureField("API key", text: $key, prompt: Text(stored ? "Saved in Keychain" : "Paste your key"))
            HStack {
                Button("Save to Keychain") { store(key) }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                if stored { Button("Remove", role: .destructive) { store("") } }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text(name)
        } footer: {
            Text(footer)
        }
        .onAppear { stored = current() != nil }
    }

    private func store(_ value: String) {
        do {
            try Keychain.setKey(value, service: service)
            stored = current() != nil
            message = value.isEmpty ? "Removed." : stored ? saved() : nil
        } catch { message = error.localizedDescription }
        key = ""
    }
}
