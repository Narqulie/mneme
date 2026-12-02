import MnemeCore
import SwiftUI

struct SettingsView: View {
    let model: LibraryModel
    @State private var key = ""
    @State private var stored = Keychain.tgdbKey() != nil
    @State private var message: String?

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
        }
        .formStyle(.grouped)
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
