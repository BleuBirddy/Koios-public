import Foundation
import Observation

/// The library: an index (`library.json`) plus the copied files, both stored in
/// Application Support on the device. Folders live in a separate
/// `folders.json` (see the Folders section). Covers live in `Covers/`,
/// managed by `CoverStore`.
@MainActor
@Observable
final class LibraryStore {
    struct ImportSummary {
        /// Adds another import's results (one per target folder).
        mutating func add(_ other: ImportSummary) {
            imported += other.imported
            alreadyInLibrary += other.alreadyInLibrary
            updates += other.updates
            failures += other.failures
            restoreReports += other.restoreReports
        }

        /// Successfully imported books, paired with the picker URL of their original.
        var imported: [(book: Book, originalURL: URL)] = []
        /// Files identical to a book already in the library. Nothing was
        /// added: the copy was deleted again.
        var alreadyInLibrary: [Book] = []
        /// Files that look like a newer copy of a book already in the library.
        /// Already copied in; nothing changes until the user picks
        /// `applyUpdate`, `addAsNewBook` or `discard` for each.
        var updates: [PendingUpdate] = []
        var failures: [String] = []
        /// One line per Koios export folder restored (see `restore`). Its
        /// books aren't in `imported`: the originals are the backup itself,
        /// so Koios never offers to delete them.
        var restoreReports: [String] = []
    }

    /// An imported file with the same name as a book in the library but
    /// different contents (an AO3 work with new chapters, say).
    struct PendingUpdate: Identifiable {
        let id = UUID()
        let existingID: Book.ID
        let copied: BookImporter.Copied
        let originalURL: URL
        /// Where it goes if the user keeps both.
        let folderID: Folder.ID?
        /// EPUB title and authors of the new file.
        let identity: WorkIdentity?
    }

    /// How many books each Recent row shows.
    static let recentRowLimit = 10

    private(set) var books: [Book] = []
    private(set) var loadError: String?
    /// Set when library.json exists but can't be decoded (damaged, or written
    /// by a newer Koios with a format this build doesn't know). Nothing is
    /// saved while it's set: saving would replace the real index with an
    /// empty one, and the next launch's stray-file cleanup would then delete
    /// every book file.
    private var indexIsUnreadable = false

    private(set) var folders: [Folder] = []
    /// Which folder each book is in. Books not listed are at the top level.
    private var bookFolders: [Book.ID: Folder.ID] = [:]

    /// Bumped when a book's cover changes, so cover views reload. In memory only.
    private var coverRevisions: [Book.ID: Int] = [:]

    /// How folder screens order books, and which kinds of books the library
    /// shows. Remembered in UserDefaults by the app's own library; a test
    /// library (`root` set) starts from the defaults and saves nothing.
    var sort: LibrarySort = .opened {
        didSet { if remembersViewSettings { UserDefaults.standard.set(sort.rawValue, forKey: LibrarySort.storageKey) } }
    }
    var filter: LibraryFilter = .all {
        didSet { if remembersViewSettings { UserDefaults.standard.set(filter.rawValue, forKey: LibraryFilter.storageKey) } }
    }
    private let remembersViewSettings: Bool

    /// Series suggestions answered "Not Now", by `SeriesSuggestion.id`.
    private var dismissedSuggestions: Set<String> = [] {
        didSet {
            if remembersViewSettings {
                UserDefaults.standard.set(Array(dismissedSuggestions), forKey: Self.dismissedSuggestionsKey)
            }
        }
    }
    private static let dismissedSuggestionsKey = "koios.dismissedSeriesSuggestions"

    let libraryFolder: URL
    /// Highlights, notes and bookmarks, one file per book (see `MarkStore`).
    let marks: MarkStore
    private let indexURL: URL
    private let foldersURL: URL

    /// `root` is for tests: a library in its own folder instead of the app's.
    init(fileManager: FileManager = .default, root: URL? = nil) {
        let support = root ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koios", isDirectory: true)
        libraryFolder = support.appendingPathComponent("Books", isDirectory: true)
        indexURL = support.appendingPathComponent("library.json")
        foldersURL = support.appendingPathComponent("folders.json")
        marks = MarkStore(folder: support.appendingPathComponent("Marks", isDirectory: true))
        remembersViewSettings = root == nil
        if remembersViewSettings {
            let defaults = UserDefaults.standard
            sort = defaults.string(forKey: LibrarySort.storageKey).flatMap(LibrarySort.init) ?? .opened
            filter = defaults.string(forKey: LibraryFilter.storageKey).flatMap(LibraryFilter.init) ?? .all
            dismissedSuggestions = Set(defaults.stringArray(forKey: Self.dismissedSuggestionsKey) ?? [])
        }
        try? fileManager.createDirectory(at: libraryFolder, withIntermediateDirectories: true)
        load()
        // After `load()`: folder assignments for books that no longer exist are dropped.
        loadFolders()
    }

    var sortedBooks: [Book] {
        books.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
    }

    func fileURL(for book: Book) -> URL {
        libraryFolder.appendingPathComponent(book.fileName)
    }

    func book(withID id: Book.ID) -> Book? {
        books.first { $0.id == id }
    }

    // MARK: Recent rows

    var recentlyOpened: [Book] { recent(.opened, limit: Self.recentRowLimit) }
    var recentlyFinished: [Book] { recent(.finished, limit: Self.recentRowLimit) }
    var recentlyAdded: [Book] { recent(.added, limit: Self.recentRowLimit) }

    /// Every book in a Recent list, newest first, or the first `limit`. The
    /// rows show 10; tapping a row's title shows the whole list.
    func recent(_ list: RecentList, limit: Int? = nil) -> [Book] {
        let dated = books.filter(filter.includes).compactMap { book in list.date(of: book).map { (book, $0) } }
        let sorted = dated.sorted { $0.1 > $1.1 }.map(\.0)
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    // MARK: Search

    /// Folders whose name matches and books whose title, authors (EPUB) or
    /// file name match, across the whole library. Every word of the query
    /// must appear; case, accents, underscores and punctuation are ignored.
    /// The Show filter is ignored on purpose: search is how you find a book
    /// you can't see, so it mustn't hide what the filter hides (under Series
    /// it used to miss every book that wasn't in a series).
    func search(_ query: String) -> (folders: [Folder], books: [Book]) {
        let words = ReimportMatch.normalized(query).split(separator: " ")
        guard !words.isEmpty else { return ([], []) }
        func matches(_ fields: [String]) -> Bool {
            let haystack = ReimportMatch.normalized(fields.joined(separator: " "))
            return words.allSatisfy { haystack.contains($0) }
        }
        let foundFolders = folders
            .filter { matches([$0.name]) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let foundBooks = sortedBooks.filter { book in
            matches([book.title, book.originalFileName, book.seriesName ?? ""] + (book.identity?.authors ?? []))
        }
        return (foundFolders, foundBooks)
    }

    // MARK: Import

    /// Imports into `folderID` (nil = top level), so importing from inside a
    /// folder puts the new books there.
    func importFiles(_ urls: [URL], into folderID: Folder.ID? = nil) async -> ImportSummary {
        var summary = ImportSummary()
        guard !indexIsUnreadable else {
            summary.failures.append("Nothing was imported: the library index couldn't be read.")
            return summary
        }
        let folder = libraryFolder

        for url in urls {
            if url.pathExtension.lowercased() == "zip" {
                let unpacked = await importArchive(url, into: folderID)
                summary.restoreReports.append(contentsOf: unpacked.restoreReports)
                summary.failures.append(contentsOf: unpacked.failures)
                summary.alreadyInLibrary.append(contentsOf: unpacked.alreadyInLibrary)
                summary.updates.append(contentsOf: unpacked.updates)
                continue
            }
            if let restored = await restoreIfBackup(url, into: folderID) {
                summary.restoreReports.append(restored.message)
                summary.failures.append(contentsOf: restored.failures)
                continue
            }
            do {
                let copied = try await Task.detached(priority: .userInitiated) {
                    try await BookImporter.copyIntoLibrary(from: url, libraryFolder: folder)
                }.value

                if let existing = await identicalBook(to: copied) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(copied.storedFileName))
                    summary.alreadyInLibrary.append(existing)
                    continue
                }

                let identity = await readIdentity(of: copied)
                if let existing = await bookToUpdate(with: copied, identity: identity) {
                    summary.updates.append(PendingUpdate(
                        existingID: existing.id, copied: copied, originalURL: url, folderID: folderID, identity: identity
                    ))
                    continue
                }

                let book = await addBook(copied, identity: identity, to: folderID)
                guard didCommit(book, copy: copied) else {
                    summary.failures.append(importSaveError)
                    continue
                }
                summary.imported.append((book, url))
            } catch {
                summary.failures.append(error.localizedDescription)
            }
        }
        return summary
    }

    /// Only a committed copy can be opened, counted or offered for deletion of its original.
    func didCommit(_ book: Book, copy: BookImporter.Copied) -> Bool {
        self.book(withID: book.id)?.fileName == copy.storedFileName
    }

    var importSaveError: String {
        loadError ?? "The book couldn't be saved. The original was kept."
    }

    /// Returns the candidate. Check didCommit before using it.
    private func addBook(
        _ copied: BookImporter.Copied, identity: WorkIdentity?, to folderID: Folder.ID?, addedAt: Date = Date()
    ) async -> Book {
        // New imports start with no status.
        var book = Book(
            id: UUID(),
            // A folder's name has no extension to drop ("Vol. 1" stays whole).
            title: copied.title ?? (copied.format == .audiobook
                ? copied.originalFileName
                : (copied.originalFileName as NSString).deletingPathExtension),
            format: copied.format,
            fileName: copied.storedFileName,
            originalFileName: copied.originalFileName,
            addedAt: addedAt,
            lastOpenedAt: nil,
            originalBookmark: copied.originalBookmark,
            originalDeletedByKoios: false,
            position: nil,
            status: nil,
            finishedAt: nil,
            identity: identity
        )
        // Readium can't open RAR, and PDF doesn't go through it: both keep the file name as the title.
        if copied.format.hasReadiumMetadata, let title = await ReadiumService.shared.title(of: fileURL(for: book)) {
            book.title = title
        }
        let info = await readSeries(of: book)
        book.series = info.series
        book.fandoms = info.fandoms.isEmpty ? nil : info.fandoms
        book.metadataScan = SeriesMetadata.currentScan
        book.pdfKind = copied.pdfKind
        books.append(book)
        guard save() else {
            books.removeLast()
            try? FileManager.default.removeItem(at: fileURL(for: book))
            return book
        }
        if let folderID, folder(withID: folderID) != nil {
            bookFolders[book.id] = folderID
            saveFolders()
        }
        return book
    }

    // MARK: Updating from a newer file

    /// Title and authors of a just-copied file: EPUB package, or audio tags
    /// (already read at import). Nil for comics and PDFs.
    private func readIdentity(of copied: BookImporter.Copied) async -> WorkIdentity? {
        if let identity = copied.identity { return identity }
        guard copied.format == .epub else { return nil }
        let file = libraryFolder.appendingPathComponent(copied.storedFileName)
        return await Task.detached(priority: .userInitiated) { WorkIdentity.read(epubAt: file) }.value
    }

    /// Reads title and authors for EPUBs that don't have them yet (imported
    /// before this existed). Once per book: a book with no metadata is stored
    /// as `.unknown` so it isn't read again. Also run at launch, so search
    /// finds authors.
    func fillMissingIdentities() async {
        let missing = books.filter { $0.format == .epub && $0.identity == nil }.map { ($0.id, fileURL(for: $0)) }
        guard !missing.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) {
            missing.map { ($0.0, WorkIdentity.read(epubAt: $0.1)) }
        }.value
        for (id, identity) in found {
            update(id) { $0.identity = identity }
        }
        save()
    }

    /// Checks PDFs that don't know yet whether they're comics (imported
    /// before Koios saved it). Once per book, at launch, in the background.
    func fillMissingPDFKinds() async {
        let missing = books.filter { $0.format == .pdf && $0.pdfKind == nil }.map { ($0.id, fileURL(for: $0)) }
        guard !missing.isEmpty else { return }
        let found = await Task.detached(priority: .utility) {
            missing.map { ($0.0, PDFNavigation.kind(of: $0.1)) }
        }.value
        for (id, kind) in found {
            update(id) { $0.pdfKind = kind }
        }
        save()
    }

    /// PDFs Koios couldn't sort itself, waiting for the reader to say.
    var unsurePDFs: [Book] {
        books.filter { $0.format == .pdf && $0.pdfKind == .unsure }
    }

    /// The reader's answer (or a change from the book's menu).
    func setPDFKind(_ kind: PDFKind, for id: Book.ID) {
        update(id) { $0.pdfKind = kind }
        save()
    }

    // MARK: Series

    private func readSeries(of book: Book) async -> FileSeriesInfo {
        let (format, url) = (book.format, fileURL(for: book))
        return await Task.detached(priority: .userInitiated) { SeriesMetadata.read(format: format, at: url) }.value
    }

    /// Reads series (and AO3 fandoms) for books imported before Koios knew
    /// how, or before it learned a new source. Once per book per scan
    /// version; a series set by hand is kept. Run at launch.
    func fillMissingSeries() async {
        let stale = books.filter { ($0.metadataScan ?? 0) < SeriesMetadata.currentScan }.map { ($0.id, $0.format, fileURL(for: $0)) }
        guard !stale.isEmpty else { return }
        let found = await Task.detached(priority: .utility) {
            stale.map { ($0.0, SeriesMetadata.read(format: $0.1, at: $0.2)) }
        }.value
        for (id, info) in found {
            update(id) { book in
                if book.series?.isManual != true { book.series = info.series }
                book.fandoms = info.fandoms.isEmpty ? nil : info.fandoms
                book.metadataScan = SeriesMetadata.currentScan
            }
        }
        save()
    }

    /// "Set Series…": a blank name takes the book out of any series (and
    /// keeps the file's series from coming back).
    func setSeries(_ id: Book.ID, name: String, number: Double?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { $0.series = BookSeries(name: name, number: name.isEmpty ? nil : number, isManual: true) }
        save()
    }

    /// Every book in a series, anywhere in the library, as shelves (two or
    /// more books) and single rows, series A to Z. The Series filter's top level.
    var allSeriesEntries: [LibraryOrder.ShelfEntry] {
        LibraryOrder.shelves(LibraryOrder.arrange(books, by: .series, showing: .series))
    }

    /// One series's books in reading order: in one folder, or (nil folder and
    /// `wholeLibrary`) everywhere.
    func books(inSeries name: String, folderID: Folder.ID?, wholeLibrary: Bool) -> [Book] {
        let key = LibraryOrder.seriesKey(name)
        let pool = wholeLibrary ? LibraryOrder.arrange(books, by: .series, showing: filter) : self.books(in: folderID)
        return pool.filter { $0.seriesName.map(LibraryOrder.seriesKey) == key }.sorted(by: LibraryOrder.inSeriesOrder)
    }

    /// Like `books(inSeries:)` but whatever the Show filter is. Moving a
    /// series uses this: under Books, an audiobook in the series is hidden
    /// from the shelf but must still move with it.
    func allBooks(inSeries name: String, folderID: Folder.ID?, wholeLibrary: Bool) -> [Book] {
        let key = LibraryOrder.seriesKey(name)
        let pool = wholeLibrary ? books : allBooks(in: folderID)
        return pool.filter { $0.seriesName.map(LibraryOrder.seriesKey) == key }.sorted(by: LibraryOrder.inSeriesOrder)
    }

    /// Groups the library could make, for the library to offer one at a time.
    var seriesSuggestions: [SeriesSuggestion] {
        SeriesSuggestions.find(in: books, dismissed: dismissedSuggestions)
    }

    /// The user confirmed a suggestion (possibly renamed): its books become a
    /// series set by hand, numbered from their titles where they had numbers.
    func accept(_ suggestion: SeriesSuggestion, as name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        for id in suggestion.bookIDs {
            update(id) { $0.series = BookSeries(name: name, number: suggestion.numbers[id], isManual: true) }
        }
        save()
    }

    /// After a series is set by hand: other books by the same author that
    /// are in no series yet, to offer adding. Uses the author of the given
    /// books only when they all share one.
    func sameAuthorBooks(as bookIDs: [Book.ID]) -> [Book] {
        let grouped = bookIDs.compactMap { book(withID: $0) }
        let keys = Set(grouped.map { LibraryOrder.authorKey($0) })
        guard keys.count == 1, let key = keys.first ?? nil else { return [] }
        return books
            .filter { $0.series == nil && !bookIDs.contains($0.id) && LibraryOrder.authorKey($0) == key }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The number the next book added to a series gets: one after the
    /// highest number in it, or after how many books it has.
    func nextNumber(inSeries name: String) -> Double {
        let key = LibraryOrder.seriesKey(name)
        let members = books.filter { $0.seriesName.map(LibraryOrder.seriesKey) == key }
        return (members.compactMap(\.series?.number).max() ?? Double(members.count)) + 1
    }

    /// Adds books to a series in the order given, numbered from `nextNumber`.
    func add(_ bookIDs: [Book.ID], toSeries name: String) {
        let first = nextNumber(inSeries: name)
        for (offset, id) in bookIDs.enumerated() {
            update(id) { $0.series = BookSeries(name: name, number: first + Double(offset), isManual: true) }
        }
        save()
    }

    /// Renames a series everywhere in the library, so its books stay on one
    /// shelf. Renaming to another series's name merges the two, which is how
    /// a series the files split ("DCC" and "Dungeon Crawler Carl") is fixed.
    func renameSeries(_ name: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { return }
        for id in memberIDs(ofSeries: name) {
            // Manual, so the file's old name isn't read back over it.
            update(id) { $0.series = BookSeries(name: newName, number: $0.series?.number, isManual: true) }
        }
        save()
    }

    /// Puts a series's books in the order given (dragged on the series
    /// screen). They keep the numbers they already had, reshuffled, when
    /// those are all set and distinct, so a folder's slice of a series
    /// doesn't collide with books elsewhere; otherwise they're numbered 1, 2, 3.
    func reorder(_ bookIDs: [Book.ID], inSeries name: String) {
        let current = bookIDs.compactMap { book(withID: $0)?.series?.number }
        let numbers = current.count == bookIDs.count && Set(current).count == current.count
            ? current.sorted()
            : bookIDs.indices.map { Double($0 + 1) }
        for (id, number) in zip(bookIDs, numbers) {
            update(id) { $0.series = BookSeries(name: name, number: number, isManual: true) }
        }
        save()
    }

    /// Takes every book out of a series. Stored as an empty manual series
    /// (like Remove from Series), so the files can't regroup them.
    func ungroupSeries(_ name: String) {
        for id in memberIDs(ofSeries: name) {
            update(id) { $0.series = BookSeries(name: "", number: nil, isManual: true) }
        }
        save()
    }

    /// Books that could be added to a series: everything not already in it,
    /// books in no series first (the likely ones), then A to Z.
    func booksOutside(series name: String) -> [Book] {
        let key = LibraryOrder.seriesKey(name)
        return books
            .filter { $0.seriesName.map(LibraryOrder.seriesKey) != key }
            .sorted { a, b in
                if (a.seriesName == nil) != (b.seriesName == nil) { return a.seriesName == nil }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
    }

    private func memberIDs(ofSeries name: String) -> [Book.ID] {
        let key = LibraryOrder.seriesKey(name)
        return books.filter { $0.seriesName.map(LibraryOrder.seriesKey) == key }.map(\.id)
    }

    func dismiss(_ suggestion: SeriesSuggestion) {
        dismissedSuggestions.insert(suggestion.id)
    }

    /// A book whose file is byte-for-byte the same as a just-copied one,
    /// whatever either is called. Only files of the same size are compared,
    /// so this stays cheap.
    private func identicalBook(to copied: BookImporter.Copied) async -> Book? {
        let newFile = libraryFolder.appendingPathComponent(copied.storedFileName)
        let candidates = books.filter { $0.format == copied.format }.map { ($0, fileURL(for: $0)) }
        let match = await Task.detached(priority: .userInitiated) { () -> Book.ID? in
            let size = { (url: URL) in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1 }
            let newSize = size(newFile)
            for (book, file) in candidates where size(file) == newSize {
                if FileManager.default.contentsEqual(atPath: newFile.path, andPath: file.path) { return book.id }
            }
            return nil
        }.value
        return match.flatMap { book(withID: $0) }
    }

    /// The book a just-copied file would update: same format, the same file
    /// name or (EPUB) the same title and authors (see `ReimportMatch`).
    /// Identical files never get here (`identicalBook`). When several match,
    /// the most recently opened wins.
    private func bookToUpdate(with copied: BookImporter.Copied, identity: WorkIdentity?) async -> Book? {
        if identity != nil { await fillMissingIdentities() }
        let candidates = books
            .filter { book in
                guard book.format == copied.format else { return false }
                if ReimportMatch.isSameFile(copied.originalFileName, as: book.originalFileName) { return true }
                guard let identity, let existing = book.identity else { return false }
                return ReimportMatch.isSameWork(identity, as: existing)
            }
            .sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        return candidates.first
    }

    /// Points the existing book at the new file and deletes the previous copy.
    /// Title (so a rename sticks), position, status, folder and custom cover
    /// are kept; an automatic cover is made again from the new file. The file
    /// name drops a copy number the new file picked up ("The Tower 2.epub"
    /// stays "The Tower.epub"), so the next download still matches by name.
    /// On a failed index write the previous book stays in the library.
    func applyUpdate(_ pending: PendingUpdate) async -> Book {
        guard var refreshed = book(withID: pending.existingID) else {
            return await addAsNewBook(pending)
        }
        refreshed.fileName = pending.copied.storedFileName
        let info = await readSeries(of: refreshed)
        // Re-read after suspension so rollback retains any intervening edits.
        guard let old = book(withID: pending.existingID) else {
            return await addAsNewBook(pending)
        }
        let oldFile = fileURL(for: old)
        guard oldFile != fileURL(for: refreshed) else { return old }
        update(old.id) { book in
            book.fileName = pending.copied.storedFileName
            // A newer chapter can join a series; a series set by hand stays.
            if book.series?.isManual != true { book.series = info.series }
            book.fandoms = info.fandoms.isEmpty ? nil : info.fandoms
            book.metadataScan = SeriesMetadata.currentScan
            book.originalFileName = ReimportMatch.nameToKeep(
                existing: book.originalFileName, new: pending.copied.originalFileName
            )
            book.identity = pending.identity
            book.originalBookmark = pending.copied.originalBookmark
            book.originalDeletedByKoios = false
            book.status = ReadingStatusRules.statusAfterUpdate(book.status)
            // The newer file is checked afresh.
            book.pdfKind = pending.copied.pdfKind
        }
        // Saved before deleting, so a crash in between can't leave the index
        // pointing at a missing file.
        guard save() else {
            update(old.id) { $0 = old }
            discard(pending)
            return old
        }
        try? FileManager.default.removeItem(at: oldFile)
        ComicPageCache.remove(bookID: old.id)
        await CoverStore.shared.fileChanged(for: old.id)
        coverRevisions[old.id, default: 0] += 1
        return book(withID: old.id) ?? old
    }

    /// The user chose to keep both: the new file becomes its own book.
    func addAsNewBook(_ pending: PendingUpdate) async -> Book {
        await addBook(pending.copied, identity: pending.identity, to: pending.folderID)
    }

    /// The user cancelled: forget the new copy.
    func discard(_ pending: PendingUpdate) {
        try? FileManager.default.removeItem(at: libraryFolder.appendingPathComponent(pending.copied.storedFileName))
    }

    /// Deletes originals in Files after the user confirmed. Returns messages for
    /// the ones that couldn't be deleted.
    func deleteOriginals(_ items: [(book: Book, originalURL: URL)]) async -> [String] {
        guard !items.isEmpty else { return [] }
        // A byte-identical copy that isn't on the durable index is unsafe:
        // launch cleanup treats all unindexed files as abandoned imports.
        guard save() else { return [importSaveError] }
        var failures: [String] = []
        for item in items {
            guard book(withID: item.book.id)?.fileName == item.book.fileName else {
                failures.append("The library copy changed. Kept \(item.book.originalFileName) in Files.")
                continue
            }
            do {
                let copy = fileURL(for: item.book)
                try await Task.detached(priority: .userInitiated) {
                    try BookImporter.deleteOriginal(at: item.originalURL, matching: copy)
                }.value
                update(item.book.id) {
                    $0.originalDeletedByKoios = true
                    $0.originalBookmark = nil
                }
            } catch {
                failures.append(
                    "Couldn't delete the original of \(item.book.originalFileName). Check both files "
                        + "before removing anything in Files. (\(error.localizedDescription))"
                )
            }
        }
        save()
        return failures
    }

    // MARK: Remove

    /// True when the original is gone from Files, so removing the book from
    /// Koios would delete the last copy Koios knows about.
    func holdsOnlyCopy(of book: Book) -> Bool {
        if book.originalDeletedByKoios { return true }
        guard let bookmark = book.originalBookmark else { return true }
        return BookImporter.resolveOriginal(bookmark) == nil
    }

    func remove(_ book: Book) {
        try? FileManager.default.removeItem(at: fileURL(for: book))
        ComicPageCache.remove(bookID: book.id)
        marks.removeAll(for: book.id)
        let id = book.id
        Task { await CoverStore.shared.removeCovers(for: id) }
        coverRevisions[id] = nil
        books.removeAll { $0.id == book.id }
        save()
        if bookFolders.removeValue(forKey: book.id) != nil { saveFolders() }
    }

    // MARK: Delete everything

    /// The "Delete Entire Library" option: every book file, cover, cached
    /// comic page, folder, series and reading place goes. Reading settings,
    /// sort and filter stay, since they belong to the app, not the library.
    /// The view asks three times before calling this; nothing here asks.
    ///
    /// Returns the names of book files that couldn't be deleted (normally
    /// none). The index is emptied anyway: a file it no longer lists is
    /// deleted by `removeStrayFiles` at the next launch.
    @discardableResult
    func deleteEverything() async -> [String] {
        let removed = books
        books = []
        folders = []
        bookFolders = [:]
        coverRevisions = [:]
        dismissedSuggestions = []
        loadError = nil
        // The user chose to replace even an index this build couldn't read.
        indexIsUnreadable = false
        save()
        saveFolders()
        marks.removeEverything()

        let fm = FileManager.default
        try? fm.removeItem(at: foldersURL.deletingLastPathComponent().appendingPathComponent("folders.unreadable.json"))
        var failed: [String] = []
        // Every file in Books, not just the listed ones: strays and files an
        // unreadable index pointed to are part of the library too.
        for name in (try? fm.contentsOfDirectory(atPath: libraryFolder.path)) ?? [] {
            do {
                try fm.removeItem(at: libraryFolder.appendingPathComponent(name))
            } catch {
                failed.append(name)
            }
        }
        for book in removed {
            ComicPageCache.remove(bookID: book.id)
            await CoverStore.shared.removeCovers(for: book.id)
        }
        // The app's own library also clears covers and pages of books it
        // didn't list (an unreadable index). A test library (`root` set)
        // shares these folders with the app, so it leaves them alone.
        if remembersViewSettings {
            for folder in [CoverStore.folder, ComicPageCache.root] {
                for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                    try? fm.removeItem(at: folder.appendingPathComponent(name))
                }
            }
        }
        return failed
    }

    // MARK: Rename

    /// Changes only the title Koios shows. The stored file (`<uuid>.<ext>`),
    /// reading position and everything keyed by the book's ID stay the same.
    /// Surrounding spaces are trimmed; an empty title is ignored.
    func rename(_ id: Book.ID, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        update(id) { $0.title = title }
        save()
    }

    // MARK: Covers

    /// Cover views key their loading on this, so they reload after a change.
    func coverRevision(for id: Book.ID) -> Int {
        coverRevisions[id, default: 0]
    }

    /// Reads `coverRevisions` first so SwiftUI re-checks after a change.
    func hasCustomCover(_ id: Book.ID) -> Bool {
        _ = coverRevisions[id]
        return CoverStore.hasCustomCover(id)
    }

    func setCustomCover(_ data: Data, for id: Book.ID) async throws {
        try await CoverStore.shared.setCustomCover(data, for: id)
        coverRevisions[id, default: 0] += 1
    }

    func resetCover(for id: Book.ID) async {
        await CoverStore.shared.resetCover(for: id)
        coverRevisions[id, default: 0] += 1
    }

    // MARK: Reading status

    /// Set from the book's menu or the finish prompt. Any status can be set
    /// at any time; nil clears it. Marking Read stamps `finishedAt` (kept if
    /// the book was already Read); any other status clears it.
    func setStatus(_ status: ReadingStatus?, for id: Book.ID) {
        update(id) { book in
            if status == .read {
                if book.status != .read || book.finishedAt == nil { book.finishedAt = Date() }
            } else {
                book.finishedAt = nil
            }
            book.status = status
        }
        save()
    }

    /// Called by the reader on every page or location change. Only ever moves
    /// an unstarted book to Reading; Read and DNF are never touched here.
    func recordProgress(_ progress: ReadingProgress, for id: Book.ID) {
        guard let book = book(withID: id),
              ReadingStatusRules.shouldMarkReading(status: book.status, progress: progress)
        else { return }
        update(id) { $0.status = .reading }
        save()
    }

    // MARK: Folders
    //
    // Saved in folders.json beside library.json, so library.json (books and
    // reading positions) is never rewritten for a folder change. That's also
    // why a book's folder is a separate map instead of a field on Book.

    func folder(withID id: Folder.ID) -> Folder? {
        folders.first { $0.id == id }
    }

    /// Folders directly inside `parentID` (nil = top level), A to Z.
    func subfolders(of parentID: Folder.ID?) -> [Folder] {
        folders
            .filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Books directly inside `folderID` (nil = top level) that the filter
    /// shows, in the chosen order. For the folder screens.
    func books(in folderID: Folder.ID?) -> [Book] {
        LibraryOrder.arrange(allBooks(in: folderID), by: sort, showing: filter)
    }

    /// Every book directly inside `folderID`, whatever the filter, recently
    /// opened first. Export uses this: a filter must never leave books out of
    /// a backup.
    func allBooks(in folderID: Folder.ID?) -> [Book] {
        sortedBooks.filter { bookFolders[$0.id] == folderID }
    }

    func folderID(of book: Book) -> Folder.ID? {
        bookFolders[book.id]
    }

    /// What's directly inside a folder. With `filtered`, `books` counts only
    /// what the Show filter lets through and `hiddenBooks` the rest, so a
    /// folder row under Finished says how many finished books it holds. The
    /// delete message and search results pass `filtered: false`: one says
    /// what will move, the other ignores the filter, so both need every book.
    func contentCounts(of folderID: Folder.ID, filtered: Bool = false) -> (books: Int, folders: Int, hiddenBooks: Int) {
        // Unsorted on purpose: this runs for every folder row.
        let all = books.filter { bookFolders[$0.id] == folderID }
        let shown = filtered ? all.filter(filter.includes).count : all.count
        return (shown, folders.filter { $0.parentID == folderID }.count, all.count - shown)
    }

    /// True when `folderID` is `ancestorID` itself or anywhere inside it.
    /// Used to stop a folder being moved into itself or its own subfolder.
    func isFolder(_ folderID: Folder.ID, inside ancestorID: Folder.ID) -> Bool {
        var current: Folder.ID? = folderID
        var seen: Set<Folder.ID> = []
        while let id = current, seen.insert(id).inserted {
            if id == ancestorID { return true }
            current = folder(withID: id)?.parentID
        }
        return false
    }

    /// Returns nil (and creates nothing) for a blank name.
    @discardableResult
    func createFolder(named name: String, in parentID: Folder.ID?) -> Folder? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let parentID, self.folder(withID: parentID) == nil { return nil }
        let folder = Folder(id: UUID(), name: name, parentID: parentID, createdAt: Date())
        folders.append(folder)
        saveFolders()
        return folder
    }

    func renameFolder(_ id: Folder.ID, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = name
        saveFolders()
    }

    /// Deletes the folder only. Its books and subfolders move up one level.
    /// No book is ever deleted here.
    func deleteFolder(_ id: Folder.ID) {
        guard let folder = self.folder(withID: id) else { return }
        for index in folders.indices where folders[index].parentID == id {
            folders[index].parentID = folder.parentID
        }
        for (bookID, folderID) in bookFolders where folderID == id {
            // Assigning nil removes the entry, which means "top level".
            bookFolders[bookID] = folder.parentID
        }
        folders.removeAll { $0.id == id }
        saveFolders()
    }

    func move(book id: Book.ID, to folderID: Folder.ID?) {
        if let folderID, folder(withID: folderID) == nil { return }
        bookFolders[id] = folderID
        saveFolders()
    }

    /// Moves several books with one save: a whole series into a folder.
    func move(books ids: [Book.ID], to folderID: Folder.ID?) {
        if let folderID, folder(withID: folderID) == nil { return }
        for id in ids { bookFolders[id] = folderID }
        saveFolders()
    }

    /// Ignored if `parentID` is the folder itself or inside it.
    func moveFolder(_ id: Folder.ID, to parentID: Folder.ID?) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        if let parentID {
            guard folder(withID: parentID) != nil, !isFolder(parentID, inside: id) else { return }
        }
        folders[index].parentID = parentID
        saveFolders()
    }

    // MARK: Reading state

    func markOpened(_ id: Book.ID) {
        update(id) { $0.lastOpenedAt = Date() }
        save()
    }

    func savePosition(_ position: ReadingPosition, for id: Book.ID) {
        update(id) { $0.position = position }
        save()
    }

    // MARK: Persistence

    private func update(_ id: Book.ID, _ change: (inout Book) -> Void) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        change(&books[index])
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return }
        do {
            let data = try Data(contentsOf: indexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            books = try decoder.decode([Book].self, from: data)
            // Drop entries whose file went missing so the reader never opens a ghost.
            books.removeAll { !FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
            removeStrayFiles()
        } catch {
            indexIsUnreadable = true
            loadError = "The library index couldn't be read, so your books aren't showing. Nothing has been "
                + "deleted, and Koios won't change the library until this is fixed. If you installed an "
                + "older version of Koios, install the newer one again. (\(error.localizedDescription))"
        }
    }

    /// Deletes files in the Books folder that no book points to: the new copy
    /// from an update question the app was closed on, or an old copy whose
    /// delete didn't finish. Runs at launch, before any import can start.
    private func removeStrayFiles() {
        let known = Set(books.map(\.fileName))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: libraryFolder.path)) ?? []
        for name in files where !known.contains(name) && !name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: libraryFolder.appendingPathComponent(name))
        }
    }

    /// On disk: `bookFolders` keyed by the book ID's string, since JSON object
    /// keys must be strings.
    private struct FolderIndex: Codable {
        var folders: [Folder] = []
        var bookFolders: [String: UUID] = [:]
    }

    private func loadFolders() {
        guard FileManager.default.fileExists(atPath: foldersURL.path) else { return }
        let index: FolderIndex
        do {
            let data = try Data(contentsOf: foldersURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            index = try decoder.decode(FolderIndex.self, from: data)
        } catch {
            // Keep the unreadable file so the next save can't wipe the only copy.
            let backup = foldersURL.deletingLastPathComponent().appendingPathComponent("folders.unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: foldersURL, to: backup)
            loadError = "Your folders couldn't be read, so books show at the top level. "
                + "The old folder file was kept as folders.unreadable.json. (\(error.localizedDescription))"
            return
        }

        folders = index.folders
        let folderIDs = Set(folders.map(\.id))
        // A folder whose parent is missing, or whose parents loop back to it,
        // moves to the top level instead of disappearing.
        for i in folders.indices {
            guard let parentID = folders[i].parentID else { continue }
            if !folderIDs.contains(parentID) || isFolder(parentID, inside: folders[i].id) {
                folders[i].parentID = nil
            }
        }

        let bookIDs = Set(books.map(\.id))
        bookFolders = [:]
        for (key, folderID) in index.bookFolders {
            guard let bookID = UUID(uuidString: key), bookIDs.contains(bookID), folderIDs.contains(folderID) else {
                continue
            }
            bookFolders[bookID] = folderID
        }
    }

    private func saveFolders() {
        do {
            let index = FolderIndex(
                folders: folders,
                bookFolders: Dictionary(uniqueKeysWithValues: bookFolders.map { ($0.key.uuidString, $0.value) })
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(index).write(to: foldersURL, options: [.atomic])
        } catch {
            loadError = "Your folders couldn't be saved: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard !indexIsUnreadable else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(books)
            try data.write(to: indexURL, options: [.atomic])
            return true
        } catch {
            loadError = "The library index couldn't be saved: \(error.localizedDescription)"
            return false
        }
    }
}

// MARK: - Restore

/// Importing a folder that holds `Koios Backup.json` (a Koios library or
/// folder export) restores it: books
/// come back with their folders, status, place, series, titles, dates and
/// custom covers.
///
/// A restore never undoes something done in Koios since the backup. For a
/// book that's already here: the more recent reading place wins; status and
/// series are taken from the backup only where Koios has none; Koios's title
/// and folder stay; highlights, notes and bookmarks are merged.
///
/// Two versions of the same book (an AO3 work exported before and after new
/// chapters) are never both kept and never asked about one by one: the copy
/// with more chapters stays, or the larger file when that's a tie. This
/// covers a backup book against one already in Koios, and two versions
/// inside the same backup (the second one meets the first).
extension LibraryStore {
    struct RestoreResult {
        var message: String
        var failures: [String] = []
    }

    /// Nil when `url` isn't a Koios export folder, so the caller imports it
    /// as usual.
    fileprivate func restoreIfBackup(_ url: URL, into targetID: Folder.ID?) async -> RestoreResult? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard isFolder, FileManager.default.fileExists(atPath: url.appendingPathComponent(KoiosBackup.fileName).path) else {
            return nil
        }
        return await restore(from: url, into: targetID)
    }

    /// `folder` must already be readable (security scope started).
    func restore(from folder: URL, into targetID: Folder.ID?) async -> RestoreResult {
        let name = folder.lastPathComponent
        let backup: KoiosBackup
        do {
            backup = try await Task.detached(priority: .userInitiated) { try BackupLimits.read(in: folder) }.value
        } catch {
            return RestoreResult(message: "\u{201C}\(name)\u{201D} wasn't restored: \(error.localizedDescription).")
        }

        var result = RestoreResult(message: "")
        var counts = (added: 0, merged: 0, replaced: 0)

        // A folder export comes back as that folder; a library export's top
        // level is wherever the import was started.
        var base = targetID
        if let rootName = backup.rootFolderName.map(BackupLimits.text), !rootName.isEmpty {
            base = folderNamed(rootName, in: targetID)
        }
        var made: [[String]: Folder.ID?] = [[]: base]
        func folderID(for path: [String]) -> Folder.ID? {
            let path = BackupLimits.folderPath(path)
            if let known = made[path] { return known }
            let parent = folderID(for: Array(path.dropLast()))
            let id = folderNamed(path.last!, in: parent)
            made[path] = id
            return id
        }
        for path in backup.folders { _ = folderID(for: path) }

        let libraryFolder = self.libraryFolder
        for entry in backup.books {
            guard let file = BackupLimits.resolve(entry.path, inside: folder) else {
                result.failures.append("A book listed in \u{201C}\(name)\u{201D} was skipped: its place in the backup isn\u{2019}t valid.")
                continue
            }
            do {
                let copied = try await Task.detached(priority: .userInitiated) {
                    try await BookImporter.copyIntoLibrary(from: file, libraryFolder: libraryFolder)
                }.value
                let newFile = libraryFolder.appendingPathComponent(copied.storedFileName)

                if let existing = await identicalBook(to: copied) {
                    try? FileManager.default.removeItem(at: newFile)
                    await merge(entry, into: existing.id, from: folder)
                    counts.merged += 1
                    continue
                }

                let identity = await readIdentity(of: copied)
                if let existing = await bookToUpdate(with: copied, identity: identity) {
                    let oldFile = fileURL(for: existing)
                    let newIsFuller = await Task.detached(priority: .userInitiated) {
                        VersionPick.isFuller(newFile, than: oldFile, format: copied.format)
                    }.value
                    if newIsFuller {
                        let pending = PendingUpdate(
                            existingID: existing.id, copied: copied, originalURL: file, folderID: nil, identity: identity
                        )
                        let kept = await applyUpdate(pending)
                        guard didCommit(kept, copy: copied) else {
                            result.failures.append(importSaveError)
                            continue
                        }
                        await merge(entry, into: kept.id, from: folder)
                        counts.replaced += 1
                    } else {
                        try? FileManager.default.removeItem(at: newFile)
                        await merge(entry, into: existing.id, from: folder)
                        counts.merged += 1
                    }
                    continue
                }

                let book = await addBook(copied, identity: identity, to: folderID(for: entry.folder), addedAt: entry.addedAt)
                guard didCommit(book, copy: copied) else {
                    result.failures.append(importSaveError)
                    continue
                }
                await applyAll(entry, to: book.id, from: folder)
                counts.added += 1
            } catch {
                result.failures.append(error.localizedDescription)
            }
        }
        save()

        var parts = ["\(counts.added) \(counts.added == 1 ? "book" : "books") added"]
        if counts.merged > 0 { parts.append("\(counts.merged) already here, kept with the most recent reading place") }
        if counts.replaced > 0 {
            parts.append("\(counts.replaced) replaced by a fuller copy from the backup")
        }
        result.message = "Restored \u{201C}\(name)\u{201D}: " + parts.joined(separator: "; ") + "."
        return result
    }

    /// A new book from the backup: everything the backup knows.
    private func applyAll(_ entry: KoiosBackup.Entry, to id: Book.ID, from folder: URL) async {
        update(id) { book in
            let title = BackupLimits.text(entry.title)
            if !title.isEmpty { book.title = title }
            book.lastOpenedAt = entry.lastOpenedAt
            book.position = entry.position
            book.status = entry.status.flatMap(ReadingStatus.init(rawValue:))
            book.finishedAt = entry.finishedAt
            if let series = entry.series { book.series = Self.cleaned(series) }
            if let original = entry.originalFileName.map(BackupLimits.text), !original.isEmpty {
                book.originalFileName = original
            }
            if let kind = Self.backupPDFKind(entry, for: book) { book.pdfKind = kind }
        }
        if let backupMarks = entry.marks { marks.merge(backupMarks, into: id) }
        await restoreCover(entry, to: id, from: folder)
    }

    /// The backup's comic/book answer, for a PDF only, and never "unsure".
    private static func backupPDFKind(_ entry: KoiosBackup.Entry, for book: Book) -> PDFKind? {
        guard book.format == .pdf, let kind = entry.pdfKind.flatMap(PDFKind.init(rawValue:)), kind != .unsure else { return nil }
        return kind
    }

    /// A book Koios already has: fill gaps, never overwrite.
    private func merge(_ entry: KoiosBackup.Entry, into id: Book.ID, from folder: URL) async {
        update(id) { book in
            if let theirs = entry.position, theirs.updatedAt > (book.position?.updatedAt ?? .distantPast) {
                book.position = theirs
            }
            if book.status == nil, let status = entry.status.flatMap(ReadingStatus.init(rawValue:)) {
                book.status = status
                book.finishedAt = book.finishedAt ?? entry.finishedAt
            }
            // A series removed by hand is an empty manual one: leave it removed.
            if book.seriesName == nil, book.series?.isManual != true, let series = entry.series {
                book.series = Self.cleaned(series)
            }
            if let opened = entry.lastOpenedAt, opened > (book.lastOpenedAt ?? .distantPast) {
                book.lastOpenedAt = opened
            }
            // Only where this library has no answer of its own yet.
            if book.pdfKind == nil || book.pdfKind == .unsure, let kind = Self.backupPDFKind(entry, for: book) {
                book.pdfKind = kind
            }
        }
        // Marks are merged one by one, newest change winning, so highlights
        // made since the backup stay and ones deleted since stay deleted.
        if let backupMarks = entry.marks { marks.merge(backupMarks, into: id) }
        if !CoverStore.hasCustomCover(id) { await restoreCover(entry, to: id, from: folder) }
    }

    private static func cleaned(_ series: BookSeries) -> BookSeries {
        BookSeries(name: BackupLimits.text(series.name), number: series.number, isManual: series.isManual)
    }

    /// Goes through `setCustomCover`, which decodes and shrinks the image
    /// with the same size limits as a cover picked from Files.
    private func restoreCover(_ entry: KoiosBackup.Entry, to id: Book.ID, from folder: URL) async {
        guard let path = entry.customCover, let url = BackupLimits.resolve(path, inside: folder) else { return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        guard size <= CoverStore.maxSourceBytes, let data = try? Data(contentsOf: url) else { return }
        try? await setCustomCover(data, for: id)
    }

    /// The folder called `name` inside `parentID`, made if there isn't one,
    /// so restoring into a library that already has "Fanfic" fills that
    /// folder instead of adding "Fanfic" again.
    func folderNamed(_ name: String, in parentID: Folder.ID?) -> Folder.ID? {
        if let existing = subfolders(of: parentID).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return existing.id
        }
        return createFolder(named: name, in: parentID)?.id ?? parentID
    }
}

/// Which of two versions of the same book to keep.
enum VersionPick {
    /// True when `new` should replace `old`: more chapters (EPUB spine
    /// entries), or with the same count (or not an EPUB) a larger file. A
    /// tie keeps the book already in Koios.
    nonisolated static func isFuller(_ new: URL, than old: URL, format: Book.Format) -> Bool {
        if format == .epub, let a = chapterCount(new), let b = chapterCount(old), a != b {
            return a > b
        }
        return size(of: new) > size(of: old)
    }

    nonisolated static func chapterCount(_ epub: URL) -> Int? {
        guard let zip = try? ZipIndex(url: epub), let package = try? EPUBCover.package(in: zip) else { return nil }
        let count = package.elements.elements.filter { $0.name == "itemref" }.count
        return count > 0 ? count : nil
    }

    /// Bytes; an audiobook is a folder, so its tracks are added up.
    nonisolated static func size(of url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true { return values.fileSize ?? 0 }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

// MARK: - .zip archives

/// A .zip picked or shared into Koios: a series or library export sent with
/// Share… (which zips folders), or books or a comic someone zipped. It's
/// unpacked into a temporary folder (`ZipUnpacker`, which holds the safety
/// rules) and then:
/// - holding `Koios Backup.json`: restored, as an export folder would be;
/// - holding books: each imported through `importFiles`, so duplicates and
///   newer versions are handled as usual, with the zip's inner folders
///   recreated;
/// - holding only images: imported as a comic (a CBZ is a zip of images).
/// Books from a zip are never offered for "delete the original": the
/// originals are inside the zip, and the temporary copies are deleted.
extension LibraryStore {
    /// How many books a .zip would become, read from its table of contents
    /// without unpacking (a 2 GB zip of comics answers at once). The view
    /// asks before a zip turns into several books. Each book file counts
    /// once. Nil for a Koios export (it's restored as a whole, nothing
    /// to ask) or a file that can't be read (the import reports that).
    nonisolated static func archiveBookCount(_ zip: URL) -> Int? {
        let didAccess = zip.startAccessingSecurityScopedResource()
        defer { if didAccess { zip.stopAccessingSecurityScopedResource() } }
        guard let index = try? ZipIndex(url: zip) else { return nil }
        var books = 0
        for entry in index.entries where !entry.path.hasSuffix("/") {
            let parts = entry.path.split(separator: "/")
            guard let name = parts.last, !name.hasPrefix("."), !parts.contains("__MACOSX") else { continue }
            if name == KoiosBackup.fileName { return nil }
            let ext = (String(name) as NSString).pathExtension.lowercased()
            guard let format = Book.Format(fileExtension: ext), Book.Format.importable.contains(format) else { continue }
            books += 1
        }
        return books
    }

    func importArchive(_ zip: URL, into targetID: Folder.ID?) async -> ImportSummary {
        var summary = ImportSummary()
        let name = zip.lastPathComponent
        let didAccess = zip.startAccessingSecurityScopedResource()
        defer { if didAccess { zip.stopAccessingSecurityScopedResource() } }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Unzip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let base = BookExporter.safeName(zip.deletingPathExtension().lastPathComponent)
        let unpacked = work.appendingPathComponent(base, isDirectory: true)
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                // Coordinated, so iCloud Drive downloads the file first.
                var coordinationError: NSError?
                var unpackError: Error?
                NSFileCoordinator().coordinate(readingItemAt: zip, options: [.withoutChanges], error: &coordinationError) { readURL in
                    do { try ZipUnpacker.unpack(readURL, into: unpacked) } catch { unpackError = error }
                }
                if let error = unpackError ?? coordinationError { throw error }
            }.value
        } catch {
            summary.failures.append("\u{201C}\(name)\u{201D} wasn\u{2019}t imported: \(error.localizedDescription).")
            return summary
        }

        // A zipped folder ("Saga.zip" holding "Saga/") is that folder.
        let root = Self.singleFolder(in: unpacked) ?? unpacked

        if FileManager.default.fileExists(atPath: root.appendingPathComponent(KoiosBackup.fileName).path) {
            let restored = await restore(from: root, into: targetID)
            summary.restoreReports.append(restored.message)
            summary.failures.append(contentsOf: restored.failures)
            return summary
        }

        let items = Self.importableItems(in: root)
        var added = 0
        // Said out loud, so audio in a zip never just disappears, and a zipped
        // audiobook with cover art isn't mistaken for a comic.
        let hasAudio = BookImporter.containsAudio(root)
        if items.isEmpty, hasAudio {
            summary.failures.append("\u{201C}\(name)\u{201D} wasn\u{2019}t imported: audiobooks aren\u{2019}t in this version of Koios.")
            return summary
        }
        if hasAudio {
            summary.failures.append("Audio files in \u{201C}\(name)\u{201D} were skipped: audiobooks aren\u{2019}t in this version of Koios.")
        }
        if items.isEmpty {
            guard Self.containsImages(root) else {
                summary.failures.append("\u{201C}\(name)\u{201D} has no books or comics Koios can open.")
                return summary
            }
            let comic = work.appendingPathComponent("\(base).cbz")
            try? FileManager.default.copyItem(at: zip, to: comic)
            let inner = await importFiles([comic], into: targetID)
            added += inner.imported.count
            merge(inner, into: &summary)
        } else {
            for (folderPath, urls) in Dictionary(grouping: items, by: \.folder).sorted(by: { $0.key.joined(separator: "/") < $1.key.joined(separator: "/") }) {
                var folderID = targetID
                for part in folderPath { folderID = folderNamed(part, in: folderID) }
                let inner = await importFiles(urls.map(\.url), into: folderID)
                added += inner.imported.count
                merge(inner, into: &summary)
            }
        }
        summary.restoreReports.append("Imported \(added) \(added == 1 ? "book" : "books") from \u{201C}\(name)\u{201D}.")
        return summary
    }

    /// Everything but `imported`, whose originals are temporary copies.
    private func merge(_ inner: ImportSummary, into summary: inout ImportSummary) {
        summary.failures.append(contentsOf: inner.failures)
        summary.alreadyInLibrary.append(contentsOf: inner.alreadyInLibrary)
        summary.updates.append(contentsOf: inner.updates)
        summary.restoreReports.append(contentsOf: inner.restoreReports)
    }

    private static func visibleContents(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func singleFolder(in folder: URL) -> URL? {
        let contents = visibleContents(of: folder)
        guard contents.count == 1, let only = contents.first, isFolder(only) else { return nil }
        return only
    }

    /// Books to import and the folder path (inside the zip) each goes in.
    private static func importableItems(in root: URL) -> [(url: URL, folder: [String])] {
        var found: [(url: URL, folder: [String])] = []
        func walk(_ folder: URL, _ path: [String]) {
            guard path.count < ZipUnpacker.maxDepth else { return }
            for item in visibleContents(of: folder) {
                if isFolder(item) {
                    walk(item, path + [item.lastPathComponent])
                } else if let format = Book.Format(fileExtension: item.pathExtension), Book.Format.importable.contains(format) {
                    found.append((item, path))
                }
            }
        }
        walk(root, [])
        return found
    }

    private static func containsImages(_ root: URL) -> Bool {
        let images: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic"]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if images.contains(url.pathExtension.lowercased()) { return true }
        }
        return false
    }
}
