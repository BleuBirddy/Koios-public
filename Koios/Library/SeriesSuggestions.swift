import Foundation

/// "These look like a series: group them?" Offered, never applied on its
/// own: a guess from titles can be wrong ("The Tower" and "The Tower Guard"),
/// and a book silently put on the wrong shelf looks lost.
struct SeriesSuggestion: Identifiable, Equatable {
    enum Kind: String {
        /// Same title with different numbers: "Dungeon Crawler Carl Book 2".
        case numberedTitles = "titles"
        /// AO3 works by the same author in the same fandom, in no AO3 series.
        case authorFandom = "ao3"
    }

    /// Stable across launches, so "Not Now" sticks: kind plus the grouping key.
    let id: String
    let kind: Kind
    /// What the shelf would be called; editable before grouping.
    let name: String
    /// In reading order.
    let bookIDs: [Book.ID]
    /// Series numbers found in the titles (numbered titles only).
    let numbers: [Book.ID: Double]
}

enum SeriesSuggestions {
    /// Suggestions for books in no series, biggest group first.
    static func find(in books: [Book], dismissed: Set<String>) -> [SeriesSuggestion] {
        // A series removed by hand is an empty manual series: not offered again.
        let loose = books.filter { $0.series == nil }
        var suggestions = numberedTitles(loose) + authorFandom(loose)
        suggestions.removeAll { dismissed.contains($0.id) }
        // A book in both kinds is offered once, in the stronger (numbered) one.
        var offered = Set<Book.ID>()
        suggestions = suggestions.filter { suggestion in
            guard offered.isDisjoint(with: suggestion.bookIDs) else { return false }
            offered.formUnion(suggestion.bookIDs)
            return true
        }
        return suggestions.sorted { $0.bookIDs.count > $1.bookIDs.count }
    }

    // MARK: Numbered titles

    /// "Saga, Vol. 3", "Dungeon Crawler Carl Book 2", "Saga #12",
    /// "Wandering Inn Volume 1.5", "Saga 02" → base and number. The marker
    /// word may be followed by more title ("Book 2: Carl's Doomsday Scenario").
    private static let markedNumber = try! NSRegularExpression(
        pattern: #"^(.+?)[\s,:;\-–—(\[]+(?:(?:book|vol|volume|part|no|issue|tome)\.?\s*#?|#\s*)(\d{1,4}(?:\.\d+)?)(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let trailingNumber = try! NSRegularExpression(pattern: #"^(.+?)\s+(\d{1,3})$"#)

    static func titleParts(_ title: String) -> (base: String, number: Double)? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Book titles often put the series after the book's own name:
        // "A Parade of Horribles: Dungeon Crawler Carl, Book 8". Try the part
        // after the last colon or dash first, so every book of the series
        // shares the base "Dungeon Crawler Carl"; then the whole title.
        let candidates = [afterLastSeparator(trimmed).map { ($0, [markedNumber]) }, (trimmed, [markedNumber, trailingNumber])]
        // The bare-number rule ("Saga 02") only on the whole title: after a
        // dash, "Vol. 4" would read as a series called "Vol.".
        for case let (candidate, rules)? in candidates {
            let range = NSRange(candidate.startIndex..., in: candidate)
            for regex in rules {
                guard let match = regex.firstMatch(in: candidate, range: range),
                      let baseRange = Range(match.range(at: 1), in: candidate),
                      let numberRange = Range(match.range(at: 2), in: candidate),
                      let number = SeriesMetadata.number(String(candidate[numberRange]))
                else { continue }
                let base = candidate[baseRange].trimmingCharacters(in: CharacterSet(charactersIn: " ,:;-–—([").union(.whitespaces))
                guard base.contains(where: \.isLetter) else { continue }
                return (base, number)
            }
        }
        return nil
    }

    /// "Subtitle: Series, Book 8" → "Series, Book 8". Nil when there's no
    /// colon or spaced dash, or nothing after it.
    private static func afterLastSeparator(_ title: String) -> String? {
        let cut = [": ", " - ", " \u{2013} ", " \u{2014} "]
            .compactMap { title.range(of: $0, options: .backwards) }
            .max { $0.upperBound < $1.upperBound }
        guard let cut else { return nil }
        let tail = title[cut.upperBound...].trimmingCharacters(in: .whitespaces)
        return tail.isEmpty ? nil : tail
    }

    private static func numberedTitles(_ books: [Book]) -> [SeriesSuggestion] {
        var groups: [String: [(book: Book, base: String, number: Double)]] = [:]
        for book in books {
            guard let parts = titleParts(book.title) else { continue }
            groups[ReimportMatch.normalized(parts.base), default: []].append((book, parts.base, parts.number))
        }
        return groups.compactMap { key, members in
            // Two different numbers at least; "Saga 2" twice is a duplicate, not a series.
            guard Set(members.map(\.number)).count >= 2 else { return nil }
            let ordered = members.sorted { $0.number < $1.number }
            return SeriesSuggestion(
                id: "\(SeriesSuggestion.Kind.numberedTitles.rawValue):\(key)",
                kind: .numberedTitles,
                name: ordered[0].base,
                bookIDs: ordered.map(\.book.id),
                numbers: Dictionary(ordered.map { ($0.book.id, $0.number) }, uniquingKeysWith: { first, _ in first })
            )
        }
    }

    // MARK: AO3 author and fandom

    private static func authorFandom(_ books: [Book]) -> [SeriesSuggestion] {
        var groups: [String: [Book]] = [:]
        var names: [String: String] = [:]
        for book in books {
            guard let author = book.identity?.authors.first, !author.isEmpty,
                  let fandom = book.fandoms?.first, !fandom.isEmpty
            else { continue }
            let key = ReimportMatch.normalized(author) + "|" + ReimportMatch.normalized(fandom)
            groups[key, default: []].append(book)
            names[key] = names[key] ?? "\(fandom) by \(author)"
        }
        return groups.compactMap { key, members in
            guard members.count >= 2, let name = names[key] else { return nil }
            let ordered = members.sorted { $0.addedAt < $1.addedAt }
            return SeriesSuggestion(
                id: "\(SeriesSuggestion.Kind.authorFandom.rawValue):\(key)",
                kind: .authorFandom,
                name: name,
                bookIDs: ordered.map(\.id),
                numbers: [:]
            )
        }
    }
}
