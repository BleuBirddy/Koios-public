import Foundation

/// A book's reading status. A book with no status (`nil`) is unread; there is
/// deliberately no TBR case.
///
/// library.json stores the raw value. Never delete or rename a case: one
/// unknown value fails the whole library on load.
enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case reading
    case read
    /// Caught up on a work that isn't finished yet (an AO3 WIP). Set by hand
    /// only: Koios never checks for new chapters, it just stops asking
    /// "Finished?" until a newer file is imported.
    case awaitingUpdates
    case dnf

    var id: String { rawValue }

    var label: String {
        switch self {
        case .reading: "Reading"
        case .read: "Read"
        case .awaitingUpdates: "Awaiting Updates"
        case .dnf: "DNF"
        }
    }

    var symbolName: String {
        switch self {
        case .reading: "book"
        case .read: "checkmark.circle.fill"
        case .awaitingUpdates: "hourglass"
        case .dnf: "xmark.circle"
        }
    }
}

/// Where the reader is, in the units the status rules use.
///
/// - Comics and PDFs: pages.
/// - EPUB: Readium positions (about one phone screen of text each), treated as screens.
struct ReadingProgress: Equatable {
    enum Unit: Equatable {
        case page
        case screen
    }

    let unit: Unit
    /// 1-based.
    let current: Int
    let total: Int
}

/// The v2.0 status rules, kept free of UI and storage so they're easy to check.
enum ReadingStatusRules {
    /// An unstarted book becomes Reading once the reader moves past page or screen 2.
    /// Read and DNF are never changed automatically.
    static func shouldMarkReading(status: ReadingStatus?, progress: ReadingProgress) -> Bool {
        status == nil && progress.current > 2
    }

    /// Last 3 pages for comics and PDFs, last 2 screens for EPUB.
    static func finalStretchLength(for unit: ReadingProgress.Unit) -> Int {
        switch unit {
        case .page: 3
        case .screen: 2
        }
    }

    /// True when `current` is inside the final stretch. A book no longer than
    /// the stretch itself only counts on its last page, so a 2-page comic
    /// doesn't ask on page 1.
    static func isInFinalStretch(_ progress: ReadingProgress) -> Bool {
        guard progress.total > 0, progress.current > 0 else { return false }
        let length = finalStretchLength(for: progress.unit)
        if progress.total <= length { return progress.current >= progress.total }
        return progress.current > progress.total - length
    }

    /// Ask "mark as Read?" when the reader leaves from the final stretch.
    /// Never for a book that is already Read or Awaiting Updates: a caught-up
    /// WIP gets reopened at its end, and asking every time would nag.
    static func shouldPromptFinish(status: ReadingStatus?, progress: ReadingProgress) -> Bool {
        asksAtEnd(status) && isInFinalStretch(progress)
    }

    private static func asksAtEnd(_ status: ReadingStatus?) -> Bool {
        status != .read && status != .awaitingUpdates
    }

    // MARK: Audiobooks (v2.1)

    /// Listening time before an unstarted audiobook becomes Reading. Pages
    /// don't exist in audio; five minutes is "actually started", not a
    /// quick sample.
    static let listeningSecondsBeforeReading: Double = 5 * 60

    /// Counts listening in the current session only, so two 3-minute samples
    /// on different days don't add up to "started".
    static func shouldMarkReading(status: ReadingStatus?, listenedSeconds: Double) -> Bool {
        status == nil && listenedSeconds >= listeningSecondsBeforeReading
    }

    /// Ask "Mark as Read?" when playback reaches the very end of the book.
    /// Never for a book that is already Read or Awaiting Updates.
    static func shouldPromptFinish(status: ReadingStatus?, reachedEnd: Bool) -> Bool {
        reachedEnd && asksAtEnd(status)
    }

    /// A newer file was imported over the book: new chapters to read, so a
    /// work Awaiting Updates goes back to Reading. Other statuses stay.
    static func statusAfterUpdate(_ status: ReadingStatus?) -> ReadingStatus? {
        status == .awaitingUpdates ? .reading : status
    }
}
