@preconcurrency import CoreSpotlight
import MnemeCore
import UniformTypeIdentifiers

/// Puts every game in Spotlight. Choosing one there opens its page in Mneme.
@MainActor
enum Spotlight {
    static let domain = "games"
    static weak var model: LibraryModel?
    private static var indexed: Int?

    static func index(_ items: [GameItem]) {
        var hasher = Hasher()
        for item in items { hasher.combine(item.entryID); hasher.combine(item.title); hasher.combine(item.coverURL) }
        let signature = hasher.finalize()
        guard signature != indexed else { return }
        indexed = signature
        let searchable = items.map { item in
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
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            index.indexSearchableItems(searchable)
        }
    }

    static func identifier(_ entryID: Int64) -> String { "game-\(entryID)" }

    static func entryID(_ identifier: String) -> Int64? {
        identifier.hasPrefix("game-") ? Int64(identifier.dropFirst(5)) : nil
    }
}
