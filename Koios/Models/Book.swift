import Foundation

/// One file in the Koios library. Koios always reads its own copy (`fileName`
/// inside the library folder), never the original in Files.
struct Book: Codable, Identifiable, Hashable {
    enum Format: String, Codable, CaseIterable {
        case cbr
        case cbz
        case epub
        case pdf
        // v2.1 audiobooks. A single file keeps its own format; a folder of
        // tracks picked in Files becomes one `.audiobook`, stored as a folder
        // `<uuid>.audiobook/` with the tracks numbered in play order.
        case mp3
        case m4b
        case m4a
        case audiobook
        // v2.4. Import only: Kindle books are turned into EPUBs as they're
        // copied in (`MobiConverter`), so no stored book has these formats.
        case mobi
        case azw3
        // Import only, like Kindle: a saved web page (AO3's HTML download,
        // say) is turned into an EPUB as it's copied in (`HTMLConverter`).
        // ".htm" files are read as this too (`init(fileExtension:)`).
        case html

        /// File formats the import picker accepts (folders are picked as well,
        /// see `DocumentPicker`). The picker, import check and empty-state text
        /// all read this list. Never delete an enum case, even one removed from
        /// here: existing library.json entries must still decode (one unknown
        /// case fails the whole library).
        static let importable: [Format] = [.cbr, .cbz, .epub, .mobi, .azw3, .html, .pdf]

        /// Audio files, which this version refuses with its own message.
        static let audioTrackExtensions: Set<String> = ["mp3", "m4b", "m4a"]

        init?(fileExtension: String) {
            let ext = fileExtension.lowercased()
            self.init(rawValue: ext == "htm" ? "html" : ext)
        }

        var label: String { self == .audiobook ? "AUDIO" : rawValue.uppercased() }

        /// Converted to EPUB at import.
        var isKindle: Bool { self == .mobi || self == .azw3 }

        /// Stored as the EPUB it's turned into at import, never as itself.
        var convertsToEPUB: Bool { isKindle || self == .html }

        var isComic: Bool { self == .cbr || self == .cbz }

        /// An audiobook from an earlier build: kept, but not playable here.
        var isAudio: Bool { self == .mp3 || self == .m4b || self == .m4a || self == .audiobook }

        /// CBR, CBZ and PDF open in Koios's page pager and show "Page x of y".
        /// EPUB opens in Readium and shows a percentage.
        var opensInPager: Bool { isComic || self == .pdf }

        /// Readium can read the file's metadata for a title (EPUB OPF, CBZ
        /// ComicInfo.xml). It can't open RAR, and Koios doesn't open PDF
        /// through it; both keep the file name as the title.
        var hasReadiumMetadata: Bool { self == .epub || self == .cbz }
    }

    let id: UUID
    var title: String
    let format: Format
    /// File name inside the library folder (`<uuid>.<ext>`). Changes when the
    /// book is updated from a newer file (`LibraryStore.applyUpdate`).
    var fileName: String
    /// The name the file had in Files, kept for messages and for spotting a
    /// newer copy of the same file at import.
    var originalFileName: String
    let addedAt: Date
    var lastOpenedAt: Date?

    /// Bookmark to the original file in Files, used to tell whether Koios holds
    /// the only copy. Nil once the original was deleted through Koios.
    var originalBookmark: Data?
    var originalDeletedByKoios: Bool

    var position: ReadingPosition?

    // v2.0. Both optional, so v1 library.json files (which don't have them)
    // still decode, and every v1 book starts with no status.

    /// Nil = no status (unread). See `ReadingStatusRules` for when it changes.
    var status: ReadingStatus?
    /// When the book was last marked Read. Drives Recently Finished.
    var finishedAt: Date?

    /// EPUB title and authors from inside the file, for spotting a newer copy
    /// of the same work at import. Nil until read (older books are read the
    /// first time an EPUB is imported).
    var identity: WorkIdentity?

    // v2.1. Optional, so earlier library.json files still decode.

    /// From the file (EPUB, ComicInfo.xml) or set by hand. Drives Sort by
    /// Series and the series shelves.
    var series: BookSeries?
    /// AO3 works only: fandoms from the title page, for "same author, same
    /// fandom" suggestions.
    var fandoms: [String]?
    /// Which `SeriesMetadata.currentScan` last read this book's file; nil for
    /// books imported before series existed.
    var metadataScan: Int?

    // v2.4. Optional, so earlier library.json files still decode.

    /// PDFs only: book, comic, or unsure (`PDFNavigation.kind`). Checked at
    /// import, and once for PDFs already in the library
    /// (`LibraryStore.fillMissingPDFKinds`); nil until then. Unsure PDFs are
    /// asked about, and the answer replaces it. Picks the reader's layout and
    /// puts comic PDFs under the Comics filter.
    var pdfKind: PDFKind?

    /// How far in, 0...1, from the saved position. Pages count from the
    /// start of the page, so a book open on page 1 is 0%. Audiobooks use the
    /// share of the book listened to (their `page` is a track number).
    var fractionRead: Double? {
        guard let position else { return nil }
        if !format.isAudio, let page = position.page, let count = position.pageCount, count > 0 {
            return min(max(Double(page - 1) / Double(count), 0), 1)
        }
        return position.progression.map { min(max($0, 0), 1) }
    }

    /// Opened and more than 2% in. Read and DNF books don't count: they're
    /// done with, however far in they got.
    var isCurrentlyReading: Bool {
        guard lastOpenedAt != nil, status != .read, status != .dnf, let fraction = fractionRead else { return false }
        return fraction > 0.02
    }

    /// The series to group and sort by. A series removed by hand is stored
    /// as an empty manual one, so it isn't read back from the file.
    var seriesName: String? {
        guard let name = series?.name, !name.isEmpty else { return nil }
        return name
    }
}

/// Saved reading position.
///
/// Kept deliberately close to what later sync needs:
/// - CBR and CBZ: `page` (1-based) is the source of truth.
/// - EPUB: the Readium locator JSON plus overall `progression` (0...1),
///   which is what KOReader-style sync will have to map from.
struct ReadingPosition: Codable, Hashable {
    /// Readium locator. Nil for CBR, which doesn't go through Readium.
    /// Optional so older library.json files (where it was always set) still decode.
    var locatorJSON: String?
    var progression: Double?
    var page: Int?
    var pageCount: Int?
    var updatedAt: Date
    /// Audiobooks: seconds into the track `page` (1-based) of `pageCount`.
    /// `progression` is then the share of the whole book listened to. Optional
    /// so older positions still decode.
    var audioTime: Double?
}
