import Foundation
import GRDB

/// What an entry is, and so how it starts.
public enum EntryKind: String, Sendable, Hashable, DatabaseValueConvertible {
    case app, executable, rom   // a file on this Mac
    case stream                 // a game a Sunshine host serves (moonlight://)
    case steam, heroic          // a game its launcher starts by link (steam://, heroic://)

    /// An app or file on this Mac, which can go missing, be moved and be shown in Finder.
    public var isFile: Bool { self == .app || self == .executable || self == .rom }
}

/// A game in the user's library as the UI needs it, with catalog metadata when matched.
public struct LibraryEntry: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let title: String
    public let path: String
    public let kind: EntryKind
    public let summary: String?
    public let year: Int?
    public let genres: String?
    public let developer: String?
    public let coverSHA: String?
    public let heroSHA: String?
    public let matchState: String?   // nil = no catalog match; auto | override
    public let edited: Bool          // has local field edits
    public let favourite: Bool
    public var status: GameStatus? = nil
    public var statusAt: Int64? = nil    // when the status was set; for Finished, the finish date
    public var customArt = false        // a cover or hero the user chose
    public let lastPlayed: Int64?    // unix time of the most recent launch from Mneme
    public var playSeconds: Int64 = 0     // all finished sessions
    public var weekSeconds: Int64 = 0     // finished sessions that started in the last 7 days
    public let platform: String?     // nil: Mac app or executable; GamePlatform key; stream:<host>
    public let localCover: String?   // file path of art that came with the game

    public var isMatched: Bool { matchState != nil }
    /// A ROM waits until its system is known; everything else has a place from the start.
    public var placed: Bool { platform != nil || kind != .rom }
}

/// Fields a user can edit locally. Stored in `override`. Matching again keeps them; Change Game… and Reset Edits clear them.
public enum EditableField: String, CaseIterable, Sendable {
    case title, summary, year, genres, developer
}

/// Where a game stands in your backlog.
public enum GameStatus: String, CaseIterable, Sendable, Hashable {
    case playing, finished, dropped, wishlist

    public var name: String {
        switch self {
        case .playing: "Playing"
        case .finished: "Finished"
        case .dropped: "Dropped"
        case .wishlist: "Wishlist"
        }
    }
    public var symbol: String {
        switch self {
        case .playing: "play.circle"
        case .finished: "flag.checkered"
        case .dropped: "xmark.circle"
        case .wishlist: "star"
        }
    }
}

/// A shelf of the user's own, and the games on it.
public struct GameCollection: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let name: String
    public let entries: Set<Int64>
}

public enum ArtKind: String, Sendable, CaseIterable {
    case cover, hero
    public var name: String { self == .cover ? "Cover" : "Hero" }
}
