@preconcurrency import CoreSpotlight
import MnemeCore
import UniformTypeIdentifiers

/// Puts every game in Spotlight. Choosing one there opens its page in Mneme.
@MainActor
enum Spotlight {
    static let domain = "games"
    static weak var model: LibraryModel?
    /// What Spotlight has, by game: a hash of the fields below. Nil until the first pass of this launch, which starts over.
    private static var indexed: [Int64: Int]?

    static func index(_ items: [GameItem]) {
        let current = Dictionary(uniqueKeysWithValues: items.map { item in
            (item.entryID, [item.title, item.platformName, item.year.map(String.init) ?? "", item.summary,
                            item.coverURL?.path ?? "", item.genres.joined(separator: ",")].hashValue)
        })
        let known = indexed ?? [:]
        let gone = known.keys.filter { current[$0] == nil }.map(identifier)
        let startOver = indexed == nil
        indexed = current
        let searchable = items.filter { known[$0.entryID] != current[$0.entryID] }.map { item in
            let attributes = CSSearchableItemAttributeSet(contentType: .item)
            attributes.title = item.title
            attributes.displayName = item.title
            attributes.contentDescription = [item.platformName, item.year.map(String.init)]
                .compactMap { $0 }.joined(separator: " · ") + (item.summary.isEmpty ? "" : "\n\(item.summary)")
            attributes.thumbnailURL = item.coverURL
            attributes.keywords = ["game", "play"] + item.genres
            return CSSearchableItem(uniqueIdentifier: identifier(item.entryID), domainIdentifier: domain, attributeSet: attributes)
        }
        let index = CSSearchableIndex.default()
        if startOver {
            index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in index.indexSearchableItems(searchable) }
        } else {
            if !gone.isEmpty { index.deleteSearchableItems(withIdentifiers: gone) }
            if !searchable.isEmpty { index.indexSearchableItems(searchable) }
        }
    }

    static func identifier(_ entryID: Int64) -> String { "game-\(entryID)" }

    static func entryID(_ identifier: String) -> Int64? {
        identifier.hasPrefix("game-") ? Int64(identifier.dropFirst(5)) : nil
    }
}
