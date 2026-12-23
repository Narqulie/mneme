import Foundation

/// Title matching: normalise, then accept only exact normalised equality.
/// Anything weaker is not applied automatically.
public enum TitleMatcher {
    private static let roman: [String: String] = [
        "ii": "2", "iii": "3", "iv": "4", "v": "5", "vi": "6", "vii": "7", "viii": "8", "ix": "9", "x": "10",
    ]

    public static func normalize(_ title: String) -> String {
        var text = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        // Drop (USA), [!], [v1.2] style tags.
        text = text.replacingOccurrences(of: #"[\(\[][^\)\]]*[\)\]]"#, with: " ", options: .regularExpression)
        // "Baldur's Gate" = "Baldurs Gate", "S.T.A.L.K.E.R." = "STALKER": apostrophes and dots join letters.
        text = text.replacingOccurrences(of: #"['’.]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&", with: " and ")
        // Letters and digits of every script: "原神" must not become an empty title that equals any other.
        text = text.replacingOccurrences(of: #"[^\p{L}\p{Nd}]+"#, with: " ", options: .regularExpression)
        var words = text.split(separator: " ").map(String.init)
        if let first = words.first, ["the", "a", "an"].contains(first), words.count > 1 { words.removeFirst() }
        return words.map { roman[$0] ?? $0 }.joined(separator: " ")
    }

    private static let edition = #"(?i)[\s:,\-–—]*\b((enhanced|definitive|game of the year|goty|complete|deluxe|gold|anniversary) edition|goty|remastered|director['’]?s cut)$"#

    /// The title without a trailing edition ("The Witcher 3: Wild Hunt — Remastered" → "The Witcher 3: Wild Hunt"),
    /// or nil when there is none. The base game and its edition are the same catalog game.
    public static func baseTitle(_ title: String) -> String? {
        let base = title.replacingOccurrences(of: edition, with: "", options: .regularExpression)
        return base == title || base.isEmpty ? nil : base
    }

    /// TheGamesDB platform ids a Mac app or executable can be listed under: Mac OS and PC.
    public static let desktopPlatforms: Set<Int> = [37, 1]

    /// Best exact match on an allowed platform, or nil. Prefers Mac OS, then PC, then entries with a
    /// description. A same-named console game (a Switch "Calculator") is not a match for a Mac app.
    public static func best(for query: String, in games: [TGDBGame], platforms: Set<Int> = desktopPlatforms) -> TGDBGame? {
        let wanted = normalize(query)
        guard !wanted.isEmpty else { return nil }
        func score(_ game: TGDBGame) -> Int {
            (game.platform == 37 ? 4 : game.platform == 1 ? 2 : 0)   // Mac OS, then PC
                + ((game.overview ?? "").isEmpty ? 0 : 1)
        }
        return games.filter { platforms.contains($0.platform) && normalize($0.gameTitle) == wanted }
            .min { (score($0), -$0.id) > (score($1), -$1.id) }
    }

    /// How alike two titles are, 0 to 1, after normalising: the Dice coefficient of their letter pairs,
    /// raised to 0.85 when one title holds the other as whole words ("Civilization VI" in
    /// "Sid Meier's Civilization VI"). Only used to suggest games; never to apply a match.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = normalize(a), y = normalize(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x == y { return 1 }
        func pairs(_ text: String) -> [String: Int] {
            let chars = Array(text.replacingOccurrences(of: " ", with: ""))
            var out: [String: Int] = [:]
            for i in chars.indices.dropLast() { out[String(chars[i...i + 1]), default: 0] += 1 }
            return out
        }
        let p = pairs(x), q = pairs(y)
        let shared = p.reduce(0) { $0 + min($1.value, q[$1.key] ?? 0) }
        let total = p.values.reduce(0, +) + q.values.reduce(0, +)
        let dice = total == 0 ? 0 : 2 * Double(shared) / Double(total)
        let contains = " \(x) ".contains(" \(y) ") || " \(y) ".contains(" \(x) ")
        return max(dice, contains ? 0.85 : 0)
    }

    /// Listings worth showing a person when there is no exact match: similar titles first, Mac and PC
    /// listings (or the entry's own system) before others at the same score, at most `limit`.
    public static func suggestions(for query: String, in games: [TGDBGame], preferring preferred: Set<Int> = desktopPlatforms,
                                   minimum: Double = 0.6, limit: Int = 5) -> [(game: TGDBGame, score: Double)] {
        games.map { (game: $0, score: similarity(query, $0.gameTitle)) }
            .filter { $0.score >= minimum }
            .sorted { ($0.score, preferred.contains($0.game.platform) ? 1 : 0)
                    > ($1.score, preferred.contains($1.game.platform) ? 1 : 0) }
            .prefix(limit).map { $0 }
    }
}
