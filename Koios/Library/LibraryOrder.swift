import Foundation

/// How books are ordered inside a folder. Folders themselves stay A to Z
/// above the books.
enum LibrarySort: String, CaseIterable, Identifiable {
    case opened
    case added
    case title
    case author
    /// Also turns on the series shelves (`LibraryOrder.shelves`).
    case series

    static let storageKey = "koios.librarySort"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .opened: "Recently Opened"
        case .added: "Date Added"
        case .title: "Title"
        case .author: "Author"
        case .series: "Series"
        }
    }

    var symbolName: String {
        switch self {
        case .opened: "clock"
        case .added: "calendar.badge.plus"
        case .title: "textformat"
        case .author: "person"
        case .series: "books.vertical"
        }
    }
}

/// Which books the library shows: everything (the default), only things to
/// read, only books in a series (shown as shelves), or only
/// books with a given reading status. Applies to folders' books and the
/// Recent rows; search ignores it.
///
/// Stored by raw value, so new cases can be added at the end; an older build
/// that finds a value it doesn't know falls back to All.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case books
    case series
    /// Status Read. Called Finished here because "Read" in a menu of things
    /// to show reads like the verb.
    case finished
    case awaitingUpdates
    /// Opened and more than 2% in, not Read or DNF (`Book.isCurrentlyReading`).
    /// Worked out from the reading position, not the Reading status, so a
    /// book counts as soon as it's properly started.
    case currentlyReading
    /// CBR, CBZ and comic PDFs (`Book.pdfKind`).
    case comics

    static let storageKey = "koios.libraryFilter"

    /// The kinds of book in the order every menu lists them.
    static let kinds: [LibraryFilter] = [.all, .books, .comics, .series]

    /// The status filters in the order every menu lists them.
    static let statuses: [LibraryFilter] = [.currentlyReading, .awaitingUpdates, .finished]

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All"
        case .books: "Books"
        case .series: "Series"
        case .finished: "Finished"
        case .awaitingUpdates: ReadingStatus.awaitingUpdates.label
        case .currentlyReading: "Currently Reading"
        case .comics: "Comics"
        }
    }

    /// Filters by reading status rather than by kind of book; the menu lists
    /// them in their own group.
    var isStatus: Bool {
        switch self {
        case .finished, .awaitingUpdates, .currentlyReading: true
        case .all, .books, .series, .comics: false
        }
    }

    /// For a folder whose books are all hidden by this filter.
    var emptyTitle: String {
        switch self {
        case .all, .books: "No books here"
        case .series: "No series here"
        case .finished: "Nothing finished here"
        case .awaitingUpdates: "Nothing awaiting updates here"
        case .currentlyReading: "Nothing being read here"
        case .comics: "No comics here"
        }
    }

    var emptyDescription: String {
        self == .currentlyReading
            ? "No book in this folder has been read past the first pages."
            : isStatus
            ? "No book in this folder is marked \(label)."
            : "This folder only has other kinds of books."
    }

    var symbolName: String {
        switch self {
        case .all: "square.stack"
        case .books: "book"
        case .series: "books.vertical"
        // Outline, like the other menu icons and "Mark as Read".
        case .finished: "checkmark.circle"
        case .awaitingUpdates: ReadingStatus.awaitingUpdates.symbolName
        case .currentlyReading: "book.pages"
        case .comics: "rectangle.3.group"
        }
    }

    func includes(_ book: Book) -> Bool {
        switch self {
        case .all: true
        case .books: !book.format.isAudio
        case .series: book.seriesName != nil
        case .finished: book.status == .read
        case .awaitingUpdates: book.status == .awaitingUpdates
        case .currentlyReading: book.isCurrentlyReading
        case .comics: book.format.isComic || (book.format == .pdf && book.pdfKind == .comic)
        }
    }
}

enum LibraryOrder {
    /// The books `filter` lets through, ordered by `sort`. Ties fall back to
    /// title, so the order never jumps around between launches.
    static func arrange(_ books: [Book], by sort: LibrarySort, showing filter: LibraryFilter) -> [Book] {
        let shown = books.filter(filter.includes)
        func byTitle(_ a: Book, _ b: Book) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        switch sort {
        case .opened:
            return shown.sorted { a, b in
                let (da, db) = (a.lastOpenedAt ?? a.addedAt, b.lastOpenedAt ?? b.addedAt)
                return da == db ? byTitle(a, b) : da > db
            }
        case .added:
            return shown.sorted { a, b in a.addedAt == b.addedAt ? byTitle(a, b) : a.addedAt > b.addedAt }
        case .title:
            return shown.sorted(by: byTitle)
        case .author:
            // Books with no known author (most comics and PDFs) go last.
            return shown.sorted { a, b in
                switch (sortAuthor(a), sortAuthor(b)) {
                case let (x?, y?):
                    let order = x.localizedStandardCompare(y)
                    return order == .orderedSame ? byTitle(a, b) : order == .orderedAscending
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): return byTitle(a, b)
                }
            }
        case .series:
            // Series A to Z, each in reading order; books in no series last.
            return shown.sorted { a, b in
                switch (a.seriesName, b.seriesName) {
                case let (x?, y?):
                    // Same key as `shelves`, so one series always sorts as one run.
                    let order = seriesKey(x).localizedStandardCompare(seriesKey(y))
                    if order != .orderedSame { return order == .orderedAscending }
                    return inSeriesOrder(a, b)
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): return byTitle(a, b)
                }
            }
        }
    }

    /// Within one series: by number (1, 1.5, 2, 10), unnumbered after, then title.
    static func inSeriesOrder(_ a: Book, _ b: Book) -> Bool {
        switch (a.series?.number, b.series?.number) {
        case let (x?, y?) where x != y: return x < y
        case (.some, .none): return true
        case (.none, .some): return false
        default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// One row in Sort by Series: a shelf for a series with two or more books
    /// here, otherwise the book itself.
    enum ShelfEntry: Identifiable {
        case shelf(name: String, books: [Book])
        case book(Book)

        var id: String {
            switch self {
            case let .shelf(name, _): "shelf:" + seriesKey(name)
            case let .book(book): book.id.uuidString
            }
        }
    }

    /// Groups books already in series order. Names match ignoring case and
    /// accents ("the expanse" joins "The Expanse"), nothing looser.
    static func shelves(_ arranged: [Book]) -> [ShelfEntry] {
        var entries: [ShelfEntry] = []
        var index = 0
        while index < arranged.count {
            guard let name = arranged[index].seriesName else {
                entries.append(.book(arranged[index]))
                index += 1
                continue
            }
            let key = seriesKey(name)
            var end = index + 1
            while end < arranged.count, arranged[end].seriesName.map(seriesKey) == key { end += 1 }
            let group = Array(arranged[index ..< end])
            entries.append(group.count > 1 ? .shelf(name: name, books: group) : .book(group[0]))
            index = end
        }
        return entries
    }

    static func seriesKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Who wrote a book, for matching: "Henry, Christina" and "Christina
    /// Henry" give the same key. Nil when the file names no author.
    static func authorKey(_ book: Book) -> String? {
        sortAuthor(book).map(ReimportMatch.normalized).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The first author's surname first, the way a bookshelf is ordered:
    /// "Weir, Andy" and "Andy Weir" both sort as "Weir Andy". Tags mix the two
    /// styles; the part before a comma, otherwise the last word, is the
    /// surname. Wrong for some names ("Ursula K. Le Guin" sorts under G), which
    /// is the usual trade-off without a separate sort-name field.
    static func sortAuthor(_ book: Book) -> String? {
        guard let author = book.identity?.authors.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !author.isEmpty
        else { return nil }
        if let comma = author.firstIndex(of: ",") {
            let surname = author[..<comma].trimmingCharacters(in: .whitespaces)
            let given = author[author.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            return given.isEmpty ? surname : "\(surname) \(given)"
        }
        var words = author.split(separator: " ").map(String.init)
        guard words.count > 1 else { return author }
        let surname = words.removeLast()
        return ([surname] + words).joined(separator: " ")
    }
}
