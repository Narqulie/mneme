import MnemeCore
import SwiftUI

struct SettingsView: View {
    let model: LibraryModel
    @State private var key = ""
    @State private var stored = Keychain.tgdbKey() != nil
    @State private var message: String?
    @State private var choosingFolder = false
    @State private var gridKey = ""
    @State private var gridStored = Keychain.steamGridKey() != nil
    @State private var gridMessage: String?

    var body: some View {
        Form {
            Section {
                SecureField("API key", text: $key, prompt: Text(stored ? "Saved in Keychain" : "Paste your key"))
                HStack {
                    Button("Save to Keychain") { save() }.disabled(key.isEmpty)
                    if stored { Button("Remove", role: .destructive) { remove() } }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            } header: {
                Text("TheGamesDB")
            } footer: {
                Text("Mac and streamed games get covers and details from the Steam store, which needs no key. ROMs, and games Steam does not list, use thegamesdb.net. Its free key allows about 1,000 requests a month; each game is looked up once, which takes two or three.")
            }
            Section {
                SecureField("API key", text: $gridKey, prompt: Text(gridStored ? "Saved in Keychain" : "Paste your key"))
                HStack {
                    Button("Save to Keychain") {
                        do { try Keychain.setSteamGridKey(gridKey) } catch { gridMessage = error.localizedDescription }
                        gridKey = ""; gridStored = Keychain.steamGridKey() != nil
                    }.disabled(gridKey.isEmpty)
                    if gridStored {
                        Button("Remove", role: .destructive) { try? Keychain.setSteamGridKey(""); gridStored = false }
                    }
                }
                if let gridMessage { Text(gridMessage).font(.callout).foregroundStyle(.secondary) }
            } header: {
                Text("SteamGridDB")
            } footer: {
                Text("Optional. With a free key from steamgriddb.com (Preferences > API), Change Art… can search community covers and banners. Only the title you search for is sent.")
            }
            Section {
                ForEach(model.watched, id: \.self) { path in
                    HStack {
                        Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        Spacer()
                        Button("Stop Watching", systemImage: "minus.circle") { model.setWatched(false, URL(fileURLWithPath: path)) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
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
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        do {
            try Keychain.setTGDBKey(key)
            key = ""
            stored = true
            message = "Saved. Matching your games now; ⇧⌘R retries the ones not found."
            Task { await model.syncMetadata(newKey: true) }
        } catch { message = error.localizedDescription }
    }

    private func remove() {
        try? Keychain.setTGDBKey("")
        stored = false
        message = "Removed."
    }
}
