import Foundation

/// A game removed by hand, listed so it can be brought back.
public struct RemovedGame: Sendable, Equatable, Identifiable {
    public let path: String
    public let title: String
    public var id: String { path }

    /// `title` is nil for rows written before titles were kept; the path says what it was.
    public init(path: String, title: String?) {
        self.path = path
        if let title, !title.isEmpty { self.title = title }
        else if let stream = StreamAddress(path) { self.title = stream.app }
        else if let id = SteamLibrary.appID(path) { self.title = "Steam game \(id)" }
        else { self.title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
    }

    /// A file or folder on disk, as opposed to a game a launcher or Moonlight lists.
    public var isFile: Bool { path.hasPrefix("/") }
}
