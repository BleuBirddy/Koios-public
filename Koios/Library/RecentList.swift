import Foundation

/// The three Recent lists above the library: a row of the newest 10 each,
/// and the whole list (a reading history) behind each row's title.
enum RecentList: String, CaseIterable, Hashable {
    case opened
    case finished
    case added

    var title: String {
        switch self {
        case .opened: "Recently Opened"
        case .finished: "Recently Finished"
        case .added: "Recently Added"
        }
    }

    /// What the list is sorted by; nil keeps the book out of it.
    func date(of book: Book) -> Date? {
        switch self {
        case .opened: book.lastOpenedAt
        case .finished: book.status == .read ? book.finishedAt : nil
        case .added: book.addedAt
        }
    }

    /// "Opened", "Finished", "Added": shown before each book's date.
    var verb: String {
        switch self {
        case .opened: "Opened"
        case .finished: "Finished"
        case .added: "Added"
        }
    }
}
