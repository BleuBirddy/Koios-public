import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The library: the top level plus any folder pushed on top of it.
///
/// Every dialog (rename, remove, folder actions, Move to…, cover pickers)
/// lives here at the root and is triggered from any level through
/// `LibraryActions`, so each folder screen stays a plain list.
struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue

    /// Folders (`Folder.ID`) and full Recent lists (`RecentList`).
    @State private var path = NavigationPath()

    @State private var showsPicker = false
    /// The folder picked files go into (nil = top level).
    @State private var importTarget: Folder.ID?
    @State private var isImporting = false
    @State private var openBookID: Book.ID?

    /// Imported books whose originals the user may want deleted from Files.
    @State private var pendingOriginalDeletion: [(book: Book, originalURL: URL)] = []
    @State private var showsDeleteOriginalsDialog = false

    /// Newer copies of books already in the library, asked about one at a
    /// time before the rest of the import finishes.
    @State private var updateQueue: [LibraryStore.PendingUpdate] = []
    @State private var updateToConfirm: LibraryStore.PendingUpdate?
    /// The import being finished once every update is answered.
    @State private var importInProgress: FinishingImport?

    @State private var bookToRemove: Book?
    @State private var removalIsOnlyCopy = false

    /// Shared text for every name field (book rename, new folder, folder rename).
    @State private var nameText = ""
    @State private var bookToRename: Book?
    /// "Set Series…": the book, and the number field (the name uses `nameText`).
    @State private var bookForSeries: Book?
    @State private var seriesNumberText = ""
    /// A suggestion being confirmed; its name is edited in `nameText`.
    @State private var suggestionToGroup: SeriesSuggestion?
    /// After grouping by hand: the author's other books, to add in order.
    @State private var sameAuthorOffer: SameAuthorOffer?
    @State private var newFolderTarget: NewFolderTarget?
    @State private var folderToRename: Folder?
    @State private var folderToDelete: Folder?
    @State private var itemToMove: MoveItem?

    /// The book whose cover is being chosen, and the two pickers.
    @State private var coverTarget: Book.ID?
    @State private var showsPhotoPicker = false
    @State private var photoSelection: PhotosPickerItem?
    @State private var showsCoverFileImporter = false

    /// An export on screen (share sheet or Files picker), and its staged
    /// files, deleted once the sheet closes.
    @State private var exportJob: ExportJob?
    @State private var stagedExport: BookExporter.Staged?
    @State private var isExporting = false

    @State private var messages: [String] = []
    @State private var showsMessages = false

    /// "Delete Entire Library" asks up to three times, one alert each:
    /// are you sure, export first, and (without an export) a last warning.
    /// Separate flags, not one enum, so an alert closing can't clear the
    /// next one its button just asked for.
    @State private var showsWipeConfirm = false
    @State private var showsWipeExportOffer = false
    @State private var showsWipeFinalWarning = false
    /// Set while the export taken before a wipe is on screen.
    @State private var wipesAfterExport = false

    /// iPhone: the side menu, slid in over the library.
    @State private var showsSidebar = false
    /// iPad: the side menu tucked away, so the library has the full width.
    /// Remembered between launches.
    @AppStorage("koios.sidebarHidden") private var sidebarHidden = false
    /// The side menu's search, shown on the top-level page.
    @State private var query = ""
    /// A PDF Koios couldn't sort, being asked about: comic or book?
    @State private var pdfKindQuestion: Book?
    /// A .zip holding several books, asked about before it's unpacked.
    @State private var archiveQuestion: ArchiveQuestion?
    /// Unsure PDFs the reader put off ("Ask Later"); asked again next launch.
    @State private var pdfKindsAskedLater: Set<Book.ID> = []
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .warm }

    var body: some View {
        // One layout for both widths, so `libraryStack` keeps the same place
        // in the view tree. Folding an iPhone Duo switches between compact
        // (outer screen) and regular (inner screen); when each width had its
        // own branch, SwiftUI threw `libraryStack` away on every fold, and
        // with it the open book and any sheet: the reader reloaded, and a
        // second fold while it loaded could lose the reading place.
        HStack(spacing: 0) {
            // iPad and the open Duo: the side menu is always there.
            if sizeClass == .regular && !sidebarHidden {
                sidebar(joinsPage: true)
                    .frame(width: 270)
                    .transition(.move(edge: .leading))
                    .zIndex(1)
            }
            libraryStack
        }
        .animation(.snappy(duration: 0.3), value: sidebarHidden)
        // iPhone and the closed Duo: the side menu slides in over the library.
        .overlay(alignment: .leading) {
            if sizeClass != .regular && showsSidebar {
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                        .onTapGesture { showsSidebar = false }
                        .transition(.opacity)
                    sidebar(joinsPage: false)
                        .frame(width: 290)
                        .transition(.move(edge: .leading))
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: showsSidebar)
        .background(theme.background.ignoresSafeArea())
    }

    private func sidebar(joinsPage: Bool) -> some View {
        LibrarySidebar(
            themeRaw: $themeRaw,
            query: $query,
            theme: theme,
            joinsPage: joinsPage,
            isBusy: isImporting || isExporting,
            actions: actions,
            onPick: {
                path = NavigationPath()
                showsSidebar = false
            },
            onSearch: {
                // Results show on the top-level page.
                path = NavigationPath()
            },
            onSubmitSearch: { showsSidebar = false },
            onHide: {
                if sizeClass == .regular {
                    sidebarHidden = true
                } else {
                    showsSidebar = false
                }
            }
        )
    }

    /// The library pages, with every sheet and alert they open.
    private var libraryStack: some View {
        // Split in three: one long chain is more than the compiler can type-check.
        alerts(pickers(sheets(navigationPages)))
    }

    private var navigationPages: some View {
        NavigationStack(path: $path) {
            FolderScreen(folderID: nil, theme: theme, isImporting: isImporting || isExporting, actions: actions, sharedQuery: $query)
                .toolbar {
                    // Brings the side menu back: always on iPhone, and on
                    // iPad once it's been hidden.
                    if sizeClass != .regular || sidebarHidden {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                if sizeClass == .regular {
                                    sidebarHidden = false
                                } else {
                                    showsSidebar = true
                                }
                            } label: {
                                Label("Show Menu", systemImage: "sidebar.left")
                            }
                        }
                    }
                }
                .navigationDestination(for: Folder.ID.self) { folderID in
                    FolderScreen(folderID: folderID, theme: theme, isImporting: isImporting || isExporting, actions: actions)
                }
                .navigationDestination(for: RecentList.self) { list in
                    RecentListScreen(list: list, theme: theme, actions: actions)
                }
                .navigationDestination(for: SeriesRoute.self) { route in
                    SeriesScreen(route: route, theme: theme, actions: actions)
                }
        }
    }

    private func sheets(_ content: some View) -> some View {
        content
        // Authors of EPUBs imported before they were stored, for search.
        .task {
            await library.fillMissingIdentities()
            // Books imported before series existed: read once.
            await library.fillMissingSeries()
            // PDFs imported before Koios saved whether they're comics.
            await library.fillMissingPDFKinds()
            askAboutUnsurePDF()
        }
        .sheet(isPresented: $showsPicker) {
            DocumentPicker { urls in
                showsPicker = false
                Task { await runImport(urls) }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $sameAuthorOffer) { offer in
            SameAuthorSheet(offer: offer, theme: theme) { picked in
                library.add(picked, toSeries: offer.seriesName)
                sameAuthorOffer = nil
            }
            .environment(library)
        }
        .sheet(item: $itemToMove) { item in
            MoveToFolderView(item: item) { destination in
                switch item {
                case let .book(book): library.move(book: book.id, to: destination)
                case let .folder(folder): library.moveFolder(folder.id, to: destination)
                case let .series(_, books): library.move(books: books.map(\.id), to: destination)
                }
            }
            .environment(library)
        }
        .sheet(item: $exportJob, onDismiss: {
            if let stagedExport { BookExporter.cleanUp(stagedExport) }
            stagedExport = nil
            // The Files picker closes its sheet before it reports Save, so
            // this runs first and the answer is decided in `finishWipeExport`.
            // Only a picker swiped away never reports; give it a moment.
            if wipesAfterExport {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    if wipesAfterExport { finishWipeExport(saved: false) }
                }
            }
        }) { job in
            switch job.destination {
            case .share:
                ShareSheet(urls: job.urls) { exportJob = nil }
                    .presentationDetents([.medium, .large])
            case .files:
                ExportPicker(urls: job.urls) { saved in
                    // asCopy: by the time Save reports, the copy is written.
                    if wipesAfterExport { finishWipeExport(saved: saved) }
                    exportJob = nil
                }
                .ignoresSafeArea()
            }
        }
    }

    private func pickers(_ content: some View) -> some View {
        content
            .alert(
                archiveQuestion.map { "\u{201C}\($0.name)\u{201D} holds \($0.count) books" } ?? "",
                isPresented: isPresent($archiveQuestion),
                presenting: archiveQuestion
            ) { question in
                Button("Put in a Folder") { answer(question, .folder) }
                Button("Import Separately") { answer(question, .separately) }
                Button("Cancel", role: .cancel) { answer(question, .cancel) }
            } message: { question in
                Text("Each one becomes its own book. Put them all in a folder called \u{201C}\(question.name)\u{201D} to keep them together?")
            }
            .alert(
                pdfKindQuestion.map { "Is \u{201C}\($0.title)\u{201D} a comic or a book?" } ?? "",
                isPresented: isPresent($pdfKindQuestion),
                presenting: pdfKindQuestion
            ) { book in
                Button("Comic") { library.setPDFKind(.comic, for: book.id) }
                Button("Book") { library.setPDFKind(.book, for: book.id) }
                Button("Ask Later", role: .cancel) { pdfKindsAskedLater.insert(book.id) }
            } message: { _ in
                Text("Koios couldn't tell from its pages. Comics open on black and are listed under Comics; books get a contents list and search. You can change this later from the book's menu.")
            }
            // Asked once nothing else is on screen, so it never cuts into an
            // import's own questions.
            .onChange(of: library.unsurePDFs.map(\.id)) { askAboutUnsurePDF() }
            .onChange(of: pdfKindQuestion == nil) { askAboutUnsurePDF() }
            .onChange(of: showsDeleteOriginalsDialog) { askAboutUnsurePDF() }
            .onChange(of: updateToConfirm == nil) { askAboutUnsurePDF() }
            .onChange(of: showsMessages) { askAboutUnsurePDF() }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoSelection, matching: .images)
        .onChange(of: photoSelection) { _, item in
            guard let item, let bookID = coverTarget else { return }
            photoSelection = nil
            Task { await applyCover(from: item, to: bookID) }
        }
        .fileImporter(isPresented: $showsCoverFileImporter, allowedContentTypes: [.image]) { result in
            guard let bookID = coverTarget else { return }
            switch result {
            case let .success(url):
                Task { await applyCover(fromFile: url, to: bookID) }
            case let .failure(error):
                show(["The image couldn't be opened: \(error.localizedDescription)"])
            }
        }
        .fullScreenCover(item: Binding(
            get: { openBookID.map(BookRoute.init) },
            set: { openBookID = $0?.id }
        )) { route in
            ReaderView(bookID: route.id)
                .environment(library)
        }
        // An alert, not a confirmation dialog: iOS now shows those as a
        // popover that hides the Cancel button, leaving Delete as the only
        // visible choice. Keeping the original must be just as easy to see.
    }

    private func alerts(_ content: some View) -> some View {
        content
        .alert(deleteOriginalsTitle, isPresented: $showsDeleteOriginalsDialog) {
            Button(pendingOriginalDeletion.count == 1 ? "Delete Original" : "Delete Originals", role: .destructive) {
                let items = pendingOriginalDeletion
                pendingOriginalDeletion = []
                Task {
                    let failures = await library.deleteOriginals(items)
                    show(failures)
                }
            }
            Button("Keep in Files", role: .cancel) {
                pendingOriginalDeletion = []
                showQueuedMessages()
            }
        } message: {
            Text("Koios now has its own copy on this device. Deleting the original from Files can't be undone.")
        }
        .alert(
            removalIsOnlyCopy ? "Koios holds the only copy" : "Remove from library?",
            isPresented: isPresent($bookToRemove),
            presenting: bookToRemove
        ) { book in
            Button(removalIsOnlyCopy ? "Delete Permanently" : "Remove", role: .destructive) {
                library.remove(book)
            }
            Button("Cancel", role: .cancel) {}
        } message: { book in
            if removalIsOnlyCopy {
                Text("The original of \u{201C}\(book.title)\u{201D} is no longer in Files. Removing it from Koios deletes the file for good.")
            } else {
                Text("\u{201C}\(book.title)\u{201D} is removed from Koios. The original in Files is kept.")
            }
        }
        // Text entry uses Koios's own themed prompt (`textPrompt`), not a
        // system alert, whose white text box can't follow the theme.
        .textPrompt(
            "Rename", item: $bookToRename,
            message: { "Changes the title Koios shows. The file \u{201C}\($0.originalFileName)\u{201D} isn't changed." },
            fields: [TextPromptField(placeholder: "Title", text: $nameText)]
        ) { book in
            [TextPromptButton(title: "Save", isDisabled: isBlank(nameText)) { library.rename(book.id, to: nameText) }]
        }
        .textPrompt(
            "Series", item: $bookForSeries,
            message: { _ in "Books with the same series name share a shelf in Show \u{203A} Series and when sorted by series." },
            fields: [
                TextPromptField(placeholder: "Series name", text: $nameText),
                TextPromptField(placeholder: "Number (optional)", text: $seriesNumberText, keyboard: .decimalPad, capitalization: .never),
            ]
        ) { book in
            var buttons = [TextPromptButton(title: "Save") {
                library.setSeries(book.id, name: nameText, number: SeriesMetadata.number(seriesNumberText))
                offerSameAuthor(series: nameText, after: [book.id])
            }]
            if book.seriesName != nil {
                buttons.append(TextPromptButton(title: "Remove from Series", role: .destructive) {
                    library.setSeries(book.id, name: "", number: nil)
                })
            }
            return buttons
        }
        .textPrompt(
            "Group as a Series?", item: $suggestionToGroup,
            message: { suggestionMessage($0) },
            fields: [TextPromptField(placeholder: "Series name", text: $nameText)]
        ) { suggestion in
            [TextPromptButton(title: "Group", isDisabled: isBlank(nameText)) {
                library.accept(suggestion, as: nameText)
                offerSameAuthor(series: nameText, after: suggestion.bookIDs)
            }]
        }
        .textPrompt("New Folder", item: $newFolderTarget, fields: [TextPromptField(placeholder: "Name", text: $nameText)]) { target in
            [TextPromptButton(title: "Create", isDisabled: isBlank(nameText)) { library.createFolder(named: nameText, in: target.parentID) }]
        }
        .textPrompt("Rename Folder", item: $folderToRename, fields: [TextPromptField(placeholder: "Name", text: $nameText)]) { folder in
            [TextPromptButton(title: "Save", isDisabled: isBlank(nameText)) { library.renameFolder(folder.id, to: nameText) }]
        }
        .alert(
            folderToDelete.map { "Delete \u{201C}\($0.name)\u{201D}?" } ?? "Delete folder?",
            isPresented: isPresent($folderToDelete),
            presenting: folderToDelete
        ) { folder in
            Button("Delete Folder", role: .destructive) { library.deleteFolder(folder.id) }
            Button("Cancel", role: .cancel) {}
        } message: { folder in
            Text(deleteFolderMessage(folder))
        }
        .alert(
            updateTitle(updateToConfirm),
            isPresented: isPresent($updateToConfirm),
            presenting: updateToConfirm
        ) { pending in
            Button("Update") {
                Task {
                    let book = await library.applyUpdate(pending)
                    await finishUpdate(book, pending: pending)
                }
            }
            // Bold, the expected answer for a newer copy.
            .keyboardShortcut(.defaultAction)
            Button("Keep Both") {
                Task {
                    let book = await library.addAsNewBook(pending)
                    await finishUpdate(book, pending: pending)
                }
            }
            Button("Cancel", role: .cancel) {
                library.discard(pending)
                Task { await askNextUpdateOrFinish() }
            }
        } message: { pending in
            Text(
                "\u{201C}\(pending.copied.originalFileName)\u{201D} looks like a newer copy of this book. "
                    + "Update replaces Koios's copy with the new file and deletes the previous one; "
                    + "your place, status, folder and cover are kept."
            )
        }
        .modifier(WipeAlerts(
            bookCount: library.books.count,
            showsConfirm: $showsWipeConfirm,
            showsExportOffer: $showsWipeExportOffer,
            showsFinalWarning: $showsWipeFinalWarning,
            exportFirst: {
                Task {
                    wipesAfterExport = true
                    // A failed export already showed its error; nothing is deleted.
                    if !(await runExport(.library, to: .files, includingReadingData: true)) {
                        wipesAfterExport = false
                    }
                }
            },
            wipe: { Task { await wipeLibrary(afterExport: false) } }
        ))
        .alert("Library", isPresented: $showsMessages) {
            Button("OK", role: .cancel) { messages = [] }
        } message: {
            Text(messages.joined(separator: "\n\n"))
        }
        .onAppear {
            if let error = library.loadError { show([error]) }
        }
        // Files shared to Koios ("Open in Koios" from Safari, Files, Mail…).
        // Needs CFBundleDocumentTypes in project.yml to be offered at all.
        .onOpenURL { url in
            Task { await runSharedImport(url) }
        }
    }

    // MARK: Actions

    private var actions: LibraryActions {
        LibraryActions(
            openBook: { open($0) },
            renameBook: { book in
                nameText = book.title
                bookToRename = book
            },
            removeBook: { book in
                removalIsOnlyCopy = library.holdsOnlyCopy(of: book)
                bookToRemove = book
            },
            move: { itemToMove = $0 },
            newFolder: { parentID in
                nameText = ""
                newFolderTarget = NewFolderTarget(parentID: parentID)
            },
            renameFolder: { folder in
                nameText = folder.name
                folderToRename = folder
            },
            deleteFolder: { folderToDelete = $0 },
            importInto: { folderID in
                importTarget = folderID
                showsPicker = true
            },
            setStatus: { book, status in
                library.setStatus(status, for: book.id)
            },
            chooseCover: { book, source in
                coverTarget = book.id
                switch source {
                case .photos: showsPhotoPicker = true
                case .files: showsCoverFileImporter = true
                }
            },
            resetCover: { book in
                Task { await library.resetCover(for: book.id) }
            },
            showRecent: { path.append($0) },
            setSeries: { book in
                nameText = book.seriesName ?? ""
                seriesNumberText = book.series?.number.map(formatSeriesNumber) ?? ""
                bookForSeries = book
            },
            groupSuggestion: { suggestion in
                nameText = suggestion.name
                suggestionToGroup = suggestion
            },
            export: { item, destination, includingReadingData in
                Task { await runExport(item, to: destination, includingReadingData: includingReadingData) }
            },
            deleteLibrary: { showsWipeConfirm = true }
        )
    }

    /// "More by Christina Henry": offered right after the user groups books
    /// by hand, so a series with no info in its files (Alice, Red Queen,
    /// Looking Glass) takes one Set Series instead of three.
    private func offerSameAuthor(series name: String, after bookIDs: [Book.ID]) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = library.sameAuthorBooks(as: bookIDs)
        guard !name.isEmpty, !candidates.isEmpty else { return }
        let author = bookIDs.lazy.compactMap { library.book(withID: $0)?.identity?.authors.first }.first ?? "this author"
        Task {
            // Let the alert finish closing before the sheet comes up.
            try? await Task.sleep(for: .milliseconds(400))
            sameAuthorOffer = SameAuthorOffer(
                seriesName: name,
                prompt: "More by \(author). Tap the ones that belong to \u{201C}\(name)\u{201D}, in reading order.",
                candidates: candidates,
                firstNumber: library.nextNumber(inSeries: name)
            )
        }
    }

    /// Names the books, so the user can see what they're agreeing to.
    private func suggestionMessage(_ suggestion: SeriesSuggestion) -> String {
        let titles = suggestion.bookIDs.compactMap { library.book(withID: $0)?.title }
        let shown = titles.prefix(5).map { "\u{2022} \($0)" }.joined(separator: "\n")
        let more = titles.count > 5 ? "\n+ \(titles.count - 5) more" : ""
        return "These \(titles.count) books will share a shelf:\n\(shown)\(more)"
    }

    private var deleteOriginalsTitle: String {
        pendingOriginalDeletion.count == 1
            ? "Delete \u{201C}\(pendingOriginalDeletion[0].book.originalFileName)\u{201D} from Files?"
            : "Delete \(pendingOriginalDeletion.count) originals from Files?"
    }

    private func deleteFolderMessage(_ folder: Folder) -> String {
        let counts = library.contentCounts(of: folder.id)
        guard counts.books + counts.folders > 0 else { return "The folder is empty." }
        let destination = folder.parentID
            .flatMap { library.folder(withID: $0) }
            .map { "\u{201C}\($0.name)\u{201D}" } ?? "the top of the library"
        let contents = [
            counts.books > 0 ? plural(counts.books, "book") : nil,
            counts.folders > 0 ? plural(counts.folders, "folder") : nil,
        ].compactMap { $0 }.joined(separator: " and ")
        return "Its \(contents) move to \(destination). No books are deleted."
    }

    // MARK: Covers

    private func applyCover(from item: PhotosPickerItem, to bookID: Book.ID) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                show(["That photo couldn't be loaded."])
                return
            }
            try await library.setCustomCover(data, for: bookID)
        } catch {
            show([error.localizedDescription])
        }
    }

    /// The picked file is outside Koios's sandbox, so it needs security-scoped
    /// access while it's read. The size is checked before reading it at all.
    private func applyCover(fromFile url: URL, to bookID: Book.ID) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= CoverStore.maxSourceBytes else { throw CoverError.tooLarge }
            let data = try Data(contentsOf: url)
            try await library.setCustomCover(data, for: bookID)
        } catch {
            show([error.localizedDescription])
        }
    }

    // MARK: Export

    /// Stages the books off the main actor (a big folder takes a moment),
    /// then shows the share sheet or the Files picker.
    /// Returns whether the sheet went up (false: busy, or staging failed and
    /// the error was shown).
    @discardableResult
    private func runExport(_ item: ExportItem, to destination: ExportDestination, includingReadingData: Bool) async -> Bool {
        guard !isExporting else { return false }
        let plan = BookExporter.plan(item, in: library, includingReadingData: includingReadingData)
        isExporting = true
        defer { isExporting = false }
        do {
            let (staged, url) = try await Task.detached(priority: .userInitiated) {
                let staged = try BookExporter.stage(plan)
                do {
                    // AirDrop and most apps take files, not folders.
                    let url = destination == .share && staged.isFolder ? try BookExporter.zipped(staged) : staged.url
                    return (staged, url)
                } catch {
                    BookExporter.cleanUp(staged)
                    throw error
                }
            }.value
            stagedExport = staged
            exportJob = ExportJob(urls: [url], destination: destination)
            return true
        } catch {
            show([error.localizedDescription])
            return false
        }
    }

    /// The export taken before a wipe has ended: wipe only if it was saved.
    private func finishWipeExport(saved: Bool) {
        wipesAfterExport = false
        if saved {
            Task { await wipeLibrary(afterExport: true) }
        } else {
            show(["The export wasn't saved, so nothing was deleted."])
        }
    }

    /// The last step of "Delete Entire Library", after the alerts.
    private func wipeLibrary(afterExport exported: Bool) async {
        // Nothing may keep a book file open while it's deleted.
        openBookID = nil
        path = NavigationPath()
        let failed = await library.deleteEverything()
        // So the empty library shows its "import or restore" hint, not
        // an empty filter result.
        library.filter = .all
        var lines = [exported
            ? "Your library was saved to Files, then deleted from Koios."
            : "Your library was deleted."]
        if !failed.isEmpty {
            lines.append("\(plural(failed.count, "file")) couldn't be deleted yet. Koios deletes them the next time it opens.")
        }
        show(lines)
    }

    /// Opens a book in its reader. This version has no audiobook player, but a
    /// library from an earlier build can still hold audiobooks: they are kept,
    /// with the listening place, and say why they don't open.
    private func open(_ book: Book) {
        guard book.format.isAudio else {
            openBookID = book.id
            return
        }
        show(["Audiobooks aren\u{2019}t in this version of Koios. \u{201C}\(book.title)\u{201D} and your place in it are kept."])
    }

    // MARK: Import

    private func runImport(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        // Let the picker sheet finish dismissing before any question.
        try? await Task.sleep(for: .milliseconds(400))
        let plan = await planArchives(urls, into: importTarget)
        guard !plan.isEmpty else { return }
        isImporting = true
        var summary = LibraryStore.ImportSummary()
        for (folderID, group) in plan {
            summary.add(await library.importFiles(group, into: folderID))
        }
        isImporting = false

        messages.append(contentsOf: summary.restoreReports)
        messages.append(contentsOf: summary.failures)
        messages.append(contentsOf: summary.alreadyInLibrary.map(alreadyInLibraryMessage))
        importInProgress = FinishingImport(books: summary.imported, isShared: false)
        updateQueue = summary.updates
        // Let the picker sheet finish dismissing before presenting a dialog.
        try? await Task.sleep(for: .milliseconds(400))
        await askNextUpdateOrFinish(waits: false)
    }

    private func alreadyInLibraryMessage(_ book: Book) -> String {
        "\u{201C}\(book.title)\u{201D} is already in your library with this exact file, so nothing was added."
    }

    private func updateTitle(_ pending: LibraryStore.PendingUpdate?) -> String {
        guard let pending, let book = library.book(withID: pending.existingID) else { return "Update book?" }
        return "Update \u{201C}\(book.title)\u{201D}?"
    }

    private func finishUpdate(_ book: Book, pending: LibraryStore.PendingUpdate) async {
        if library.didCommit(book, copy: pending.copied) {
            importInProgress?.books.append((book, pending.originalURL))
        } else {
            messages.append(library.importSaveError)
        }
        await askNextUpdateOrFinish()
    }

    /// Shows the next "Update …?" question, or once all are answered finishes
    /// the import: offer to delete originals (picker), or open the book (share).
    /// `waits` lets the previous alert finish dismissing first.
    private func askNextUpdateOrFinish(waits: Bool = true) async {
        if waits { try? await Task.sleep(for: .milliseconds(350)) }
        if !updateQueue.isEmpty {
            updateToConfirm = updateQueue.removeFirst()
            return
        }
        guard let finished = importInProgress else { return }
        importInProgress = nil

        if finished.isShared {
            show([])
            // Open it straight away, which also shows the import worked.
            if let book = finished.books.first?.book {
                open(book)
            }
        } else {
            pendingOriginalDeletion = finished.books.filter { BookImporter.canOfferDeletion(of: $0.originalURL) }
            if pendingOriginalDeletion.isEmpty {
                showQueuedMessages()
            } else {
                showsDeleteOriginalsDialog = true
            }
        }
    }

    /// A file shared to Koios (Safari download, Files, Mail…). Koios doesn't
    /// open documents in place, so iOS hands over a copy in Documents/Inbox.
    /// There's no original in Files to offer deleting; the Inbox copy is
    /// removed once Koios has its own (or the import failed).
    private func runSharedImport(_ url: URL) async {
        guard url.isFileURL else { return }
        // Shared while a book is open (reading an AO3 work, fetching its new
        // chapters in Safari): close the reader first, so the update question
        // isn't hidden behind it and the open file is never replaced under it.
        // The position is already saved on every page change.
        if openBookID != nil {
            openBookID = nil
            try? await Task.sleep(for: .milliseconds(600))
        }
        let plan = await planArchives([url], into: nil)
        guard let (folderID, group) = plan.first else {
            // Cancelled: Koios won't import it, so the Inbox copy goes.
            BookImporter.removeSharedCopy(at: url)
            return
        }
        isImporting = true
        let summary = await library.importFiles(group, into: folderID)
        isImporting = false

        BookImporter.removeSharedCopy(at: url)
        messages.append(contentsOf: summary.restoreReports)
        messages.append(contentsOf: summary.failures)
        // The same file shared again: open the book Koios already has. Not
        // for a .zip, whose report says what happened to all its books.
        if let existing = summary.alreadyInLibrary.first, summary.imported.isEmpty, summary.updates.isEmpty,
           summary.restoreReports.isEmpty {
            open(existing)
            show([])
            return
        }
        messages.append(contentsOf: summary.alreadyInLibrary.map(alreadyInLibraryMessage))
        importInProgress = FinishingImport(books: summary.imported, isShared: true)
        updateQueue = summary.updates
        await askNextUpdateOrFinish(waits: false)
    }

    /// Where each picked file goes. A .zip that would become several books
    /// is asked about first: put them in a folder named after the zip,
    /// import them loose, or skip it. Nothing is unpacked before the answer.
    /// Returns groups of files by target folder, in the order picked.
    private func planArchives(_ urls: [URL], into target: Folder.ID?) async -> [(Folder.ID?, [URL])] {
        var plan: [(Folder.ID?, [URL])] = []
        func add(_ url: URL, to folderID: Folder.ID?) {
            if let last = plan.indices.last, plan[last].0 == folderID {
                plan[last].1.append(url)
            } else {
                plan.append((folderID, [url]))
            }
        }
        for url in urls {
            guard url.pathExtension.lowercased() == "zip" else { add(url, to: target); continue }
            let count = await Task.detached(priority: .userInitiated) { LibraryStore.archiveBookCount(url) }.value
            guard let count, count > 1 else { add(url, to: target); continue }
            let name = url.deletingPathExtension().lastPathComponent
            switch await ask(about: name, count: count) {
            case .folder:
                add(url, to: library.folderNamed(name, in: target))
            case .separately:
                add(url, to: target)
            case .cancel:
                continue
            }
        }
        return plan
    }

    /// Shows the zip question and waits for the answer.
    private func ask(about name: String, count: Int) async -> ArchiveQuestion.Choice {
        await withCheckedContinuation { continuation in
            archiveQuestion = ArchiveQuestion(name: name, count: count, answer: continuation)
        }
    }

    private func answer(_ question: ArchiveQuestion, _ choice: ArchiveQuestion.Choice) {
        question.answer.resume(returning: choice)
    }

    private func show(_ newMessages: [String]) {
        messages.append(contentsOf: newMessages)
        showQueuedMessages()
    }

    private func showQueuedMessages() {
        guard !messages.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            showsMessages = true
        }
    }

    /// Asks about the next PDF Koios couldn't sort, if no other question
    /// or import is on screen. A short pause lets a closing alert finish
    /// first: SwiftUI drops an alert shown while another is leaving.
    private func askAboutUnsurePDF() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard pdfKindQuestion == nil, !showsDeleteOriginalsDialog, updateToConfirm == nil,
                  !showsMessages, !isImporting, openBookID == nil,
                  let next = library.unsurePDFs.first(where: { !pdfKindsAskedLater.contains($0.id) })
            else { return }
            pdfKindQuestion = next
        }
    }

    private func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

func plural(_ count: Int, _ word: String) -> String {
    "\(count) \(word)\(count == 1 ? "" : "s")"
}

private struct BookRoute: Identifiable {
    let id: Book.ID
}

private struct ExportJob: Identifiable {
    let id = UUID()
    let urls: [URL]
    let destination: ExportDestination
}

/// An import waiting on "Update …?" answers before its last step.
private struct FinishingImport {
    /// New and updated books, with the URL of their original.
    var books: [(book: Book, originalURL: URL)]
    /// Shared to Koios (open the book after) rather than picked in Files
    /// (offer to delete the originals after).
    let isShared: Bool
}

private struct NewFolderTarget {
    /// Where the new folder goes (nil = top level).
    let parentID: Folder.ID?
}

/// Things a folder screen (or a Recent row) can ask the library root to do.
struct LibraryActions {
    var openBook: (Book) -> Void
    var renameBook: (Book) -> Void
    var removeBook: (Book) -> Void
    var move: (MoveItem) -> Void
    var newFolder: (Folder.ID?) -> Void
    var renameFolder: (Folder) -> Void
    var deleteFolder: (Folder) -> Void
    var importInto: (Folder.ID?) -> Void
    var setStatus: (Book, ReadingStatus?) -> Void
    var chooseCover: (Book, CoverSource) -> Void
    var resetCover: (Book) -> Void
    var showRecent: (RecentList) -> Void
    var setSeries: (Book) -> Void
    var groupSuggestion: (SeriesSuggestion) -> Void
    var export: (ExportItem, ExportDestination, Bool) -> Void
    /// Starts the "Delete Entire Library" questions.
    var deleteLibrary: () -> Void
}

/// One level of the library: at the top level the Recent rows, then its
/// folders (A to Z), then its books (recently opened first). Reads the
/// library itself so it updates on any change.
private struct FolderScreen: View {
    @Environment(LibraryStore.self) private var library

    /// Nil = top level.
    let folderID: Folder.ID?
    let theme: AppTheme
    let isImporting: Bool
    let actions: LibraryActions
    /// The top level: the side menu's search field. Folders have their own.
    var sharedQuery: Binding<String>?

    /// Searches the whole library, from any folder.
    @State private var ownQuery = ""
    private var query: String { sharedQuery?.wrappedValue ?? ownQuery }

    /// Select mode: tick books, then remove them all at once.
    @State private var isSelecting = false
    @State private var selection: Set<Book.ID> = []
    @State private var confirmsRemoval = false

    var body: some View {
        let subfolders = library.subfolders(of: folderID)
        let books = library.books(in: folderID)
        let showsRecentRows = folderID == nil && !RecentRowsView.isEmpty(in: library)

        Group {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults(query: query, theme: theme, actions: actions)
            } else if folderID == nil, library.filter == .series {
                AllSeriesList(theme: theme, actions: actions)
            } else if subfolders.isEmpty && books.isEmpty && !showsRecentRows {
                emptyState
            } else {
                List {
                    if !isSelecting, folderID == nil, let suggestion = library.seriesSuggestions.first {
                        SuggestionBanner(suggestion: suggestion, theme: theme, actions: actions)
                            .listRowBackground(theme.background)
                            .listRowSeparator(.hidden)
                    }

                    if showsRecentRows, !isSelecting {
                        RecentRowsView(theme: theme, actions: actions)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(theme.background)
                    }

                    // Only books can be selected, so folders step aside.
                    ForEach(isSelecting ? [] : subfolders) { folder in
                        NavigationLink(value: folder.id) {
                            FolderRow(folder: folder, counts: library.contentCounts(of: folder.id, filtered: true), theme: theme)
                        }
                        .listRowBackground(theme.background)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { actions.deleteFolder(folder) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button { actions.renameFolder(folder) } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            Button { actions.move(.folder(folder)) } label: {
                                Label("Move to\u{2026}", systemImage: "folder")
                            }
                            ExportMenu(offersReadingData: true) { actions.export(.folder(folder), $0, $1) }
                            Button(role: .destructive) { actions.deleteFolder(folder) } label: {
                                Label("Delete Folder", systemImage: "trash")
                            }
                        }
                    }

                    if library.sort == .series || library.filter == .series {
                        ShelfRows(entries: LibraryOrder.shelves(books), folderID: folderID, theme: theme, actions: actions)
                    } else {
                        BookRows(books: books, theme: theme, actions: actions, selection: isSelecting ? $selection : nil)
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(theme.background)
        .scrollContentBackground(.hidden)
        .modifier(FolderSearch(isOn: sharedQuery == nil, text: $ownQuery))
        .navigationTitle(title)
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar(books: books) }
        }
        .alert(removalTitle(books: books), isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { removeSelected(books: books) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removalMessage(books: books))
        }
        // Leaving the screen, or the list changing under it, ends select mode
        // cleanly: ticks never apply to books that aren't on screen.
        .onChange(of: books.map(\.id)) { _, ids in selection.formIntersection(ids) }
        .onDisappear { isSelecting = false; selection = [] }
        .toolbar {
            if canSelect(books: books) || isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSelecting ? "Done" : "Select") {
                        withAnimation(.snappy(duration: 0.2)) {
                            isSelecting.toggle()
                            selection = []
                        }
                    }
                }
            }
            // The top level's tools live in the side menu (`LibrarySidebar`).
            // A folder keeps its own, since they act on that folder.
            if let folderID, let folder = library.folder(withID: folderID) {
                ToolbarItem(placement: .topBarTrailing) {
                    SortFilterMenu()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Menu {
                            Button { actions.importInto(folderID) } label: {
                                Label("Import Books", systemImage: "square.and.arrow.down")
                            }
                            Button { actions.newFolder(folderID) } label: {
                                Label("New Folder", systemImage: "folder.badge.plus")
                            }
                            Divider()
                            ExportMenu(title: "Export This Folder", offersReadingData: true) { actions.export(.folder(folder), $0, $1) }
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                    }
                }
            }
        }
    }

    // MARK: Selecting several books

    /// Books listed one per row (not series shelves, not search results).
    private func canSelect(books: [Book]) -> Bool {
        !books.isEmpty && query.trimmingCharacters(in: .whitespaces).isEmpty
            && library.sort != .series && library.filter != .series
    }

    private func selectionBar(books: [Book]) -> some View {
        let allSelected = !books.isEmpty && selection.count == books.count
        return HStack(spacing: 12) {
            Button(allSelected ? "Deselect All" : "Select All") {
                selection = allSelected ? [] : Set(books.map(\.id))
            }
            .buttonStyle(.bordered)
            Spacer()
            Button(role: .destructive) {
                confirmsRemoval = true
            } label: {
                Label(selection.isEmpty ? "Remove" : "Remove \(selection.count)", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func selectedBooks(_ books: [Book]) -> [Book] {
        books.filter { selection.contains($0.id) }
    }

    private func removalTitle(books: [Book]) -> String {
        let count = selectedBooks(books).count
        return count == 1 ? "Remove 1 book?" : "Remove \(count) books?"
    }

    /// Says plainly when some of them are the last copy Koios knows about.
    private func removalMessage(books: [Book]) -> String {
        let chosen = selectedBooks(books)
        let onlyCopies = chosen.filter { library.holdsOnlyCopy(of: $0) }.count
        if onlyCopies == 0 {
            return "They're removed from Koios. The originals in Files are kept."
        }
        if onlyCopies == chosen.count {
            return chosen.count == 1
                ? "Its original is no longer in Files, so removing it deletes the file for good."
                : "Their originals are no longer in Files, so removing them deletes the files for good."
        }
        return "\(onlyCopies) of them \(onlyCopies == 1 ? "has" : "have") no original left in Files and will be deleted for good. The others are removed from Koios; their originals in Files are kept."
    }

    private func removeSelected(books: [Book]) {
        for book in selectedBooks(books) {
            library.remove(book)
        }
        selection = []
        isSelecting = false
    }

    private var title: String {
        if sharedQuery != nil, !query.trimmingCharacters(in: .whitespaces).isEmpty { return "Search" }
        // The top level is titled by the section picked in the side menu.
        guard let folderID else { return library.filter == .all ? "Home" : library.filter.label }
        return library.folder(withID: folderID)?.name ?? "Folder"
    }

    @ViewBuilder
    private var emptyState: some View {
        // The folder has books, just none of the kind being shown.
        if library.filter != .all, !library.allBooks(in: folderID).isEmpty {
            ContentUnavailableView {
                Label(library.filter.emptyTitle, systemImage: library.filter.symbolName)
            } description: {
                Text(library.filter.emptyDescription)
            } actions: {
                Button("Show All") { library.filter = .all }
                    .buttonStyle(.borderedProminent)
            }
        } else if folderID == nil {
            ContentUnavailableView {
                Label("No books yet", systemImage: "books.vertical")
            } description: {
                Text(emptyStateText)
            } actions: {
                Button("Import from Files") { actions.importInto(nil) }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("Empty folder", systemImage: "folder")
            } description: {
                Text("Use Move to\u{2026} on a book, or tap + to import straight into this folder.")
            }
        }
    }

    /// "Import .cbr and .cbz comics and .epub and .pdf books from the Files app. …"
    private var emptyStateText: String {
        let importable = Book.Format.importable
        let comics = importable.filter(\.isComic).map { ".\($0.rawValue)" }
        let books = importable.filter { !$0.isComic }.map { ".\($0.rawValue)" }
        var parts: [String] = []
        if !comics.isEmpty { parts.append("\(comics.formatted(.list(type: .and))) comics") }
        if !books.isEmpty { parts.append("\(books.formatted(.list(type: .and))) books") }
        var text = "Import \(parts.formatted(.list(type: .and))) from the Files app."
        text += " Pick a Koios export folder to restore your library."
        return text
    }
}

private struct FolderRow: View {
    let folder: Folder
    let counts: (books: Int, folders: Int, hiddenBooks: Int)
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .frame(width: 44)
                .foregroundStyle(theme.accent)

            VStack(alignment: .leading, spacing: 4) {
                Text(folder.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(2)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(theme.foreground.opacity(0.65))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private var summary: String {
        let parts = [
            counts.folders > 0 ? plural(counts.folders, "folder") : nil,
            counts.books > 0 ? plural(counts.books, "book") : nil,
        ].compactMap { $0 }
        if !parts.isEmpty { return parts.joined(separator: " \u{00B7} ") }
        // "Empty" would be wrong when the filter is only hiding its books.
        return counts.hiddenBooks > 0 ? "None shown" : "Empty"
    }
}

/// Book rows with their tap, swipe and long-press actions, for any list of
/// books (a folder, a full Recent list, search results). `detail` adds a
/// line under the title.
private struct BookRows: View {
    let books: [Book]
    let theme: AppTheme
    let actions: LibraryActions
    var detail: (Book) -> String? = { _ in nil }
    /// On a series screen: the book's number there, offered first in the
    /// swipe and the long-press menu so fixing one number is one step.
    var changeNumber: ((Book) -> Void)?
    /// Select mode: a tap ticks the book instead of opening it.
    var selection: Binding<Set<Book.ID>>?

    var body: some View {
        if let selection {
            ForEach(books) { book in
                let ticked = selection.wrappedValue.contains(book.id)
                Button {
                    if ticked { selection.wrappedValue.remove(book.id) } else { selection.wrappedValue.insert(book.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(ticked ? theme.accent : theme.foreground.opacity(0.35))
                        BookRow(book: book, theme: theme, detail: detail(book))
                    }
                }
                .listRowBackground(ticked ? theme.accent.opacity(0.1) : theme.background)
                .accessibilityAddTraits(ticked ? .isSelected : [])
            }
        } else {
            rows
        }
    }

    private var rows: some View {
        ForEach(books) { book in
            Button { actions.openBook(book) } label: {
                BookRow(book: book, theme: theme, detail: detail(book))
            }
            .listRowBackground(theme.background)
            .swipeActions(edge: .leading) {
                if let changeNumber {
                    Button { changeNumber(book) } label: {
                        Label("Number", systemImage: "number")
                    }
                    .tint(theme.accent)
                }
                Button { actions.renameBook(book) } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .tint(changeNumber == nil ? theme.accent : .gray)
                Button { actions.move(.book(book)) } label: {
                    Label("Move", systemImage: "folder")
                }
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { actions.removeBook(book) } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
            .contextMenu {
                if let changeNumber {
                    Button { changeNumber(book) } label: {
                        Label("Change Number\u{2026}", systemImage: "number")
                    }
                }
                BookMenuItems(book: book, actions: actions)
            }
        }
    }
}

struct SameAuthorOffer: Identifiable {
    let id = UUID()
    let seriesName: String
    /// The sheet's header: "More by Christina Henry…", or a plain "Add
    /// books" from a series screen.
    let prompt: String
    let candidates: [Book]
    /// What the first book tapped becomes (#2 after Alice #1).
    let firstNumber: Double
}

/// "More by Christina Henry": tap the books that belong to the series, in
/// reading order; each gets the next number. Nothing is picked up front,
/// since an author's other books are often standalones.
private struct SameAuthorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let offer: SameAuthorOffer
    let theme: AppTheme
    let onAdd: ([Book.ID]) -> Void

    /// In the order tapped, which is the order they're numbered.
    @State private var picked: [Book.ID] = []
    /// From a series screen the list is the whole library, so it needs a search.
    @State private var query = ""

    private var shown: [Book] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return offer.candidates }
        return offer.candidates.filter { $0.title.localizedStandardContains(query) || picked.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(shown) { book in
                        Button { toggle(book.id) } label: {
                            HStack(spacing: 12) {
                                BookCoverView(book: book, width: 36, theme: theme)
                                Text(book.title)
                                    .foregroundStyle(theme.foreground)
                                    .lineLimit(2)
                                Spacer()
                                if let position = picked.firstIndex(of: book.id) {
                                    Text("#" + formatSeriesNumber(offer.firstNumber + Double(position)))
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .padding(.horizontal, 8)
                                        .frame(minWidth: 28, minHeight: 28)
                                        .background(theme.accent, in: Capsule())
                                        .foregroundStyle(theme.background)
                                } else {
                                    Image(systemName: "circle")
                                        .font(.title3)
                                        .foregroundStyle(theme.foreground.opacity(0.35))
                                }
                            }
                        }
                        .listRowBackground(theme.background)
                        .accessibilityAddTraits(picked.contains(book.id) ? .isSelected : [])
                    }
                } header: {
                    Text(offer.prompt)
                        .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Title")
            .navigationTitle("Add to Series")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Add" : "Add \(picked.count)") { onAdd(picked) }
                        .disabled(picked.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ id: Book.ID) {
        if let index = picked.firstIndex(of: id) {
            picked.remove(at: index)
        } else {
            picked.append(id)
        }
    }
}

/// "1", "1.5": no trailing ".0" in the number field.
func formatSeriesNumber(_ number: Double) -> String {
    number.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
}

/// Opens one series: the shelf in one folder, or (from the Series filter's
/// top level) the series across the whole library.
struct SeriesRoute: Hashable {
    let folderID: Folder.ID?
    let name: String
    var wholeLibrary = false
}


/// Sort by Series: shelves for series with two or more books here, and
/// plain rows for everything else.
private struct ShelfRows: View {
    @Environment(LibraryStore.self) private var library

    let entries: [LibraryOrder.ShelfEntry]
    let folderID: Folder.ID?
    var wholeLibrary = false
    let theme: AppTheme
    let actions: LibraryActions

    var body: some View {
        ForEach(entries) { entry in
            switch entry {
            case let .shelf(name, books):
                NavigationLink(value: SeriesRoute(folderID: folderID, name: name, wholeLibrary: wholeLibrary)) {
                    SeriesShelfRow(name: name, books: books, theme: theme)
                }
                .listRowBackground(theme.background)
                .contextMenu {
                    let all = library.allBooks(inSeries: name, folderID: folderID, wholeLibrary: wholeLibrary)
                    Button { actions.move(.series(name: name, books: all)) } label: {
                        Label("Move Series to\u{2026}", systemImage: "folder")
                    }
                    ExportMenu(title: "Export Series", offersReadingData: true) {
                        actions.export(.series(name: name, books: all), $0, $1)
                    }
                }
            case let .book(book):
                BookRows(books: [book], theme: theme, actions: actions)
            }
        }
    }
}

/// Up to three covers fanned out, the series name and how many books.
private struct SeriesShelfRow: View {
    let name: String
    let books: [Book]
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .leading) {
                ForEach(Array(books.prefix(3).enumerated().reversed()), id: \.element.id) { index, book in
                    BookCoverView(book: book, width: 40, theme: theme)
                        .offset(x: CGFloat(index) * 7)
                }
            }
            .frame(width: 58, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(2)
                Text(plural(books.count, "book"))
                    .font(.caption)
                    .foregroundStyle(theme.foreground.opacity(0.65))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), series, \(plural(books.count, "book"))")
    }
}

/// One series's books in a folder, in reading order. Also where a series
/// the files or a suggestion got wrong is fixed: rename (or merge), add
/// books, drag into order, or ungroup. One book leaves through Set Series.
///
/// These dialogs live here rather than at the library root (unlike the
/// rest) because they change the series this screen is showing: after a
/// rename it has to follow the new name, and after ungrouping it closes.
private struct SeriesScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    let route: SeriesRoute
    let theme: AppTheme
    let actions: LibraryActions

    /// The series shown; starts as the route's and follows renames.
    @State private var name: String
    @State private var isReordering = false
    @State private var showsRename = false
    @State private var renameText = ""
    @State private var showsUngroup = false
    @State private var addOffer: SameAuthorOffer?
    /// "Move Series to…"; a sheet of its own (not the library's) so this
    /// screen can close once the books have left the folder it shows.
    @State private var seriesToMove: MoveItem?
    /// "Change Number…" on one book, and its field.
    @State private var bookToNumber: Book?
    @State private var numberText = ""

    init(route: SeriesRoute, theme: AppTheme, actions: LibraryActions) {
        self.route = route
        self.theme = theme
        self.actions = actions
        _name = State(initialValue: route.name)
    }

    var body: some View {
        let books = library.books(inSeries: name, folderID: route.folderID, wholeLibrary: route.wholeLibrary)
        Group {
            if books.isEmpty {
                ContentUnavailableView(name, systemImage: "books.vertical", description: Text("No books in this series here."))
            } else if isReordering {
                List {
                    ForEach(books) { book in
                        BookRow(book: book, theme: theme, detail: number(of: book))
                            .listRowBackground(theme.background)
                    }
                    .onMove { from, to in
                        var ids = books.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        library.reorder(ids, inSeries: name)
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, .constant(.active))
            } else {
                List {
                    BookRows(books: books, theme: theme, actions: actions, detail: number(of:)) { book in
                        numberText = book.series?.number.map(formatSeriesNumber) ?? ""
                        bookToNumber = book
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(theme.background)
        .scrollContentBackground(.hidden)
        .navigationTitle(name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isReordering {
                    Button("Done") { isReordering = false }
                        .fontWeight(.semibold)
                } else {
                    Menu {
                        // The header names the menu; the button itself is just an icon.
                        Section("Series Management") {
                            Button {
                                renameText = name
                                showsRename = true
                            } label: {
                                Label("Rename Series\u{2026}", systemImage: "pencil")
                            }
                            Button { offerBooks() } label: {
                                Label("Add Books\u{2026}", systemImage: "plus")
                            }
                            Button { isReordering = true } label: {
                                Label("Change Order", systemImage: "arrow.up.arrow.down")
                            }
                            .disabled(books.count < 2)
                            Button {
                                let all = library.allBooks(inSeries: name, folderID: route.folderID, wholeLibrary: route.wholeLibrary)
                                seriesToMove = .series(name: name, books: all)
                            } label: {
                                Label("Move Series to\u{2026}", systemImage: "folder")
                            }
                            ExportMenu(title: "Export Series", offersReadingData: true) {
                                let all = library.allBooks(inSeries: name, folderID: route.folderID, wholeLibrary: route.wholeLibrary)
                                actions.export(.series(name: name, books: all), $0, $1)
                            }
                            Button(role: .destructive) { showsUngroup = true } label: {
                                Label("Ungroup Series", systemImage: "rectangle.stack.badge.minus")
                            }
                        }
                    } label: {
                        Label("Series Management", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .textPrompt(
            "Rename Series", isPresented: $showsRename,
            message: "Renames it for every book in the series. Using another series\u{2019}s name puts both on one shelf.",
            fields: [TextPromptField(placeholder: "Series name", text: $renameText)],
            buttons: [TextPromptButton(title: "Save", isDisabled: renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                library.renameSeries(name, to: renameText)
                name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
            }]
        )
        // An alert so Cancel shows (see the delete-originals alert).
        .alert("Ungroup \u{201C}\(name)\u{201D}?", isPresented: $showsUngroup) {
            Button("Ungroup Series", role: .destructive) {
                library.ungroupSeries(name)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its books stay in your library, just not in a series. Koios won\u{2019}t regroup them from their files.")
        }
        .textPrompt(
            "Number in Series", item: $bookToNumber,
            // Decimals so a novella can sit between books (2.5).
            message: { "Where \u{201C}\($0.title)\u{201D} goes in \u{201C}\(name)\u{201D}. Use 2.5 to put it between #2 and #3. Leave empty for no number." },
            fields: [TextPromptField(placeholder: "Number", text: $numberText, keyboard: .decimalPad, capitalization: .never)]
        ) { book in
            [TextPromptButton(title: "Save") { library.setSeries(book.id, name: name, number: SeriesMetadata.number(numberText)) }]
        }
        .sheet(item: $addOffer) { offer in
            SameAuthorSheet(offer: offer, theme: theme) { picked in
                library.add(picked, toSeries: offer.seriesName)
                addOffer = nil
            }
            .environment(library)
        }
        .sheet(item: $seriesToMove) { item in
            MoveToFolderView(item: item) { destination in
                guard case let .series(_, books) = item else { return }
                library.move(books: books.map(\.id), to: destination)
                // A folder's shelf is now empty unless the move was to this
                // same folder (the sheet disables that), so go back to it.
                // The library-wide list still shows the series: stay.
                if !route.wholeLibrary { dismiss() }
            }
            .environment(library)
        }
    }

    private func number(of book: Book) -> String? {
        book.series?.number.map { "#\(formatSeriesNumber($0))" }
    }

    private func offerBooks() {
        addOffer = SameAuthorOffer(
            seriesName: name,
            prompt: "Tap the books that belong to \u{201C}\(name)\u{201D}, in reading order. Books already in another series move to this one.",
            candidates: library.booksOutside(series: name),
            firstNumber: library.nextNumber(inSeries: name)
        )
    }
}

/// The Series filter at the top level: every series in the library, A to
/// Z, whatever folder its books are in. Suggestions stay on top, since
/// they're how loose books become series.
private struct AllSeriesList: View {
    @Environment(LibraryStore.self) private var library

    let theme: AppTheme
    let actions: LibraryActions

    var body: some View {
        let entries = library.allSeriesEntries
        if entries.isEmpty && library.seriesSuggestions.isEmpty {
            ContentUnavailableView {
                Label("No series yet", systemImage: "books.vertical")
            } description: {
                Text("Books whose files name a series show up here, and so do books you group with Set Series.")
            } actions: {
                Button("Show All") { library.filter = .all }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                if let suggestion = library.seriesSuggestions.first {
                    SuggestionBanner(suggestion: suggestion, theme: theme, actions: actions)
                        .listRowBackground(theme.background)
                        .listRowSeparator(.hidden)
                }
                ShelfRows(entries: entries, folderID: nil, wholeLibrary: true, theme: theme, actions: actions)
            }
            .listStyle(.plain)
        }
    }
}

/// "Looks like a series" above the library, one suggestion at a time.
private struct SuggestionBanner: View {
    @Environment(LibraryStore.self) private var library

    let suggestion: SeriesSuggestion
    let theme: AppTheme
    let actions: LibraryActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(headline)
                    .font(.subheadline)
                    .foregroundStyle(theme.foreground)
            } icon: {
                Image(systemName: "books.vertical")
                    .foregroundStyle(theme.accent)
            }
            HStack(spacing: 12) {
                Button("Group\u{2026}") { actions.groupSuggestion(suggestion) }
                    .buttonStyle(.borderedProminent)
                Button("Not Now") { library.dismiss(suggestion) }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        // Inside a List row, keep each button's tap to itself.
        .buttonStyle(.borderless)
    }

    private var headline: AttributedString {
        let count = suggestion.bookIDs.count
        var text = AttributedString(suggestion.kind == .numberedTitles ? "Looks like a series: " : "Same author and fandom: ")
        var name = AttributedString(suggestion.name)
        name.font = .subheadline.weight(.semibold)
        text += name
        text += AttributedString(" \u{00B7} \(count) books")
        return text
    }
}

/// The whole of one Recent list, newest first, each with its date.
private struct RecentListScreen: View {
    @Environment(LibraryStore.self) private var library

    let list: RecentList
    let theme: AppTheme
    let actions: LibraryActions

    var body: some View {
        let books = library.recent(list)
        Group {
            if books.isEmpty {
                ContentUnavailableView(list.title, systemImage: "clock", description: Text("No books here yet."))
            } else {
                List {
                    BookRows(books: books, theme: theme, actions: actions) { book in
                        list.date(of: book).map {
                            "\(list.verb) \($0.formatted(.relative(presentation: .named)))"
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(theme.background)
        .scrollContentBackground(.hidden)
        .navigationTitle(list.title)
    }
}

/// Matching folders, then matching books from anywhere in the library, each
/// with the folder it's in.
private struct SearchResults: View {
    @Environment(LibraryStore.self) private var library

    let query: String
    let theme: AppTheme
    let actions: LibraryActions

    var body: some View {
        let found = library.search(query)
        if found.folders.isEmpty && found.books.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                if !found.folders.isEmpty {
                    Section("Folders") {
                        ForEach(found.folders) { folder in
                            NavigationLink(value: folder.id) {
                                FolderRow(folder: folder, counts: library.contentCounts(of: folder.id), theme: theme)
                            }
                            .listRowBackground(theme.background)
                        }
                    }
                }
                if !found.books.isEmpty {
                    Section("Books") {
                        BookRows(books: found.books, theme: theme, actions: actions) { book in
                            library.folderID(of: book).flatMap { library.folder(withID: $0) }.map { "In \($0.name)" }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}

/// Sort order and the All / Books / Comics / Series switch. The icon fills in
/// while a filter hides something, so a half-empty library never looks like
/// lost books.
private struct SortFilterMenu: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        @Bindable var library = library
        Menu {
            // Two pickers on one selection, so kinds and statuses sit in
            // separate groups but only one filter is ever on.
            Section("Show") {
                Picker("Show", selection: $library.filter) {
                    ForEach(LibraryFilter.kinds) { filter in
                        Label(filter.label, systemImage: filter.symbolName).tag(filter)
                    }
                }
                .pickerStyle(.inline)
            }
            Section {
                Picker("Show by Status", selection: $library.filter) {
                    ForEach(LibraryFilter.statuses) { filter in
                        Label(filter.label, systemImage: filter.symbolName).tag(filter)
                    }
                }
                .pickerStyle(.inline)
            }
            Section("Sort By") {
                Picker("Sort By", selection: $library.sort) {
                    ForEach(LibrarySort.allCases) { sort in
                        Label(sort.label, systemImage: sort.symbolName).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(
                "Sort and Filter",
                systemImage: library.filter == .all
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
        }
    }
}

private struct BookRow: View {
    let book: Book
    let theme: AppTheme
    var detail: String?

    var body: some View {
        HStack(spacing: 14) {
            BookCoverView(book: book, width: 44, theme: theme)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(book.format.label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Capsule().stroke(theme.foreground.opacity(0.3)))
                    StatusChip(status: book.status, theme: theme)
                    if let progress = progressLabel {
                        Text(progress)
                            .font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(theme.foreground.opacity(0.65))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(theme.foreground.opacity(0.65))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var progressLabel: String? {
        guard let position = book.position else { return nil }
        // Audiobooks store a track number in `page`; the share of the book reads better.
        if book.format.isAudio {
            return position.progression.map { "\(Int(($0 * 100).rounded()))%" }
        }
        if let page = position.page, let count = position.pageCount {
            return "Page \(page) of \(count)"
        }
        if let progression = position.progression {
            return "\(Int((progression * 100).rounded()))%"
        }
        return nil
    }
}

/// A folder's own search bar. The top level searches from the side menu instead.
private struct FolderSearch: ViewModifier {
    let isOn: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isOn {
            content.searchable(text: $text, prompt: "Title, author or file name")
        } else {
            content
        }
    }
}

/// "This zip holds N books": asked before a zip is unpacked
/// (`LibraryView.planArchives`).
struct ArchiveQuestion: Identifiable {
    enum Choice { case folder, separately, cancel }

    let id = UUID()
    let name: String
    let count: Int
    let answer: CheckedContinuation<Choice, Never>
}
