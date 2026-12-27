# Koios

Keep fanfiction, EPUBs, PDFs and comics in a private library on your device. Open CBZ and CBR files, adjust the type in EPUBs and save your notes beside the passages that inspired them. Export the whole library and choose whether to include reading data. Koios requires no account and collects no data.

[![Choose a typeface, highlight text and export a library in Koios](docs/media/Koios.png)](docs/media/Koios.mp4)

[Watch the 24-second demo](docs/media/Koios.mp4) · [Animated preview](docs/media/Koios.gif) · [Screenshots and videos](docs/media/README.md) · [Media credits](docs/media/Credits.md)

- EPUB renders through the Readium Swift Toolkit 3.11.0.
- CBR and CBZ open in Koios's own image pager (`Comics/`). RAR is read through unrar via [Unrar.swift](https://github.com/mtgto/Unrar.swift), modified locally from commit `7216007a38ac122dbdeae26cfdaf7f10775c868f` (unrar 7.23). ZIP is read by Koios's own `Library/ZipIndex.swift`.
- People bring their own DRM-free files. No store, no accounts, no server, no analytics.
- The EPUB reader blocks remote resources with WebKit content rules. Native publication requests use an offline Readium client. Embedded scripts can run on the page, and links people tap can open in another app.
- [Get help](AppStore/Support.md) · [Privacy policy](AppStore/PrivacyPolicy.md) · [Third-party notices](THIRD-PARTY-NOTICES.md). The MIT license for original Koios code does not extend to dependencies, fonts or test books. UnRAR has its own use restrictions.
- Marks, for people who mark up their books: highlights in five colours with notes, and bookmarks, in EPUBs and book PDFs; bookmarks in comics and comic PDFs. Select text → Highlight or Note…; tap a highlight to recolour it, edit its note or delete it; the list button opens Contents | Marks, and Marks exports as Markdown. Stored per book on the device (`Marks/<book ID>.json`) and carried in `Koios Backup.json`. Book PDFs open in PDFKit's `PDFView` so their text can be selected; highlights are drawn in memory and never written into the PDF.

## Build from source

This snapshot contains Koios 3.5.0 (build 17) for iOS 17 and later. It opens EPUB, PDF, CBR, CBZ, MOBI, AZW3 and saved HTML files.

Use macOS with full Xcode, an iOS Simulator runtime and XcodeGen. This release was tested with Xcode 27.3, XcodeGen 2.46.0 and iOS Simulator 27.3. Start in the repository root. The first build needs network access to download Swift packages.

```bash
brew install xcodegen
xcodegen generate
xcodebuild -resolvePackageDependencies -scheme Koios -onlyUsePackageVersionsFromResolvedFile
open Koios.xcodeproj
```

For a simulator build, choose **Koios** and an installed iPhone or iPad simulator, then press Run. No development team is configured in the public project.

### Local device signing

For a personal device build, copy `project.local.example.yml` to `project.local.yml` and replace the example values with your Apple team and a unique bundle ID. Generate with `xcodegen generate --spec project.local.yml` instead of the default command. The local override is ignored by Git. For an official release, retain the registered app identifier and supply the authorized team locally.

### Tests

List devices with `xcrun simctl list devices available`. Replace the destination with an available simulator if needed.

```bash
xcodebuild test -scheme Koios -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO -onlyUsePackageVersionsFromResolvedFile
```

The tests include local loopback listeners for WebKit controls. Keep them enabled. Test the import, Files permissions, and backup flows on a physical device with disposable test files before distribution.

### Project and dependency changes

Regenerate after changing source membership or `project.yml`. XcodeGen rewrites `Koios/Supporting/Info.plist`. Review and commit changes to the spec and plist together. Keep the [Swift package lockfile](Koios.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) with the source even though the rest of the generated project is ignored. If intentionally updating dependencies, review the revision changes and bundled notices, then repeat the locked build and tests. See [Apple’s Swift package build guidance](https://developer.apple.com/documentation/xcode/building-swift-packages-or-apps-that-use-them-in-continuous-integration-workflows).

### Known setup problems

| Problem | Fix |
| --- | --- |
| "Missing package product" for every package | Don't add weichsel/ZIPFoundation. Readium depends on its own fork with the same package identity, and SwiftPM can't resolve both. |
| `Color` is ambiguous | ReadiumNavigator exports its own `Color`. Write `SwiftUI.Color` in files that import it. |
| `Link` or `TextAlignment` is ambiguous | Same problem: write `ReadiumShared.Link` and `ReadiumNavigator.TextAlignment`. |
| iPhone missing from Xcode, "tunnel connection failed" | Check device pairing, Developer Mode and network restrictions in Xcode. |
| Koios missing from the share sheet after a plist change | Restart the phone. Don't delete the app: that wipes the library. |
| "Usage assertion requirements" when running on a device | Unlock the phone, replug it, restart the phone and Xcode, check Developer Mode. |

## Where things live

| Area | Files |
| --- | --- |
| Library storage, import, restore, .zip import | `Library/LibraryStore.swift` (restore and zip import are the extensions at the end), `Library/BookImporter.swift` |
| Sort, Show filter, search | `Library/LibraryOrder.swift`, `Views/LibraryView.swift` |
| Series | `Library/SeriesMetadata.swift`, `Library/SeriesSuggestions.swift`, series screens in `Views/LibraryView.swift` |
| Folders and moving | `Models/Folder.swift`, `Views/MoveToFolderView.swift` |
| Reading status | `Models/ReadingStatus.swift` |
| Covers | `Library/CoverStore.swift`, `Views/BookCoverView.swift` |
| Export and backup | `Library/BookExporter.swift`, `Library/KoiosBackup.swift`, `Views/ExportViews.swift` |
| Unzipping | `Library/ZipIndex.swift` (reading and streaming extraction), `Library/ZipUnpacker.swift` (whole archives, with limits) |
| EPUB reader | `Reader/ReaderViewController.swift`, `Reader/ReaderStyleFixes.swift` (Koios's page CSS and script), `Reader/PageNetworkBlock.swift` (keeps book pages offline), `Reader/TableViewController.swift` (full-screen tables) |
| Comics and PDFs | `Comics/` (comics and comic PDFs), `Reader/PDFBookReaderViewController.swift` (book PDFs), `Reader/PDFNavigation.swift` |
| iPhone Duo, rotation, resizing | `Reader/SafeAreaPinning.swift` (reader pages stay inside the side safe area), "Resizing while in front" in `Reader/ReaderViewController.swift`, the single layout in `LibraryView.body` |
| Highlights, notes, bookmarks | `Marks/` (model, limits, store, Markdown export, sheets), `Reader/EPUBMarks.swift` (Readium locators and decorations) |
| App Store | `Koios/Supporting/PrivacyInfo.xcprivacy`, `AppStore/Support.md` |
| Licenses page | `Koios/Views/LicensesView.swift`, texts in `Koios/Resources/Licenses/` |
| Privacy policy | Copy in `AppStore/PrivacyPolicy.md`, live policy at <https://bleubirddy.github.io/koios-privacy/> (`index.md` in the `BleuBirddy/koios-privacy` repo); the in-app link is at the bottom of the side menu (`Views/LibrarySidebar.swift`) |

## How the code maps to the v1 Definition of Done

| DoD item | Where |
| --- | --- |
| Opens .cbr and .cbz | `Comics/ComicArchive.swift` detects RAR vs ZIP by magic bytes (a .cbr can be a ZIP and vice versa), lists pages in natural order, rejects password-protected and multi-volume RARs. `Comics/ComicPageSource.swift` feeds pages to the reader. `Comics/ComicReaderViewController.swift` draws them. |
| Opens .epub | `Reader/ReadiumService.swift`, `Reader/ReaderViewController.swift` (Readium's EPUB navigator). |
| Opens .html and .htm | A saved web page (AO3's "Download → HTML", say) is turned into an EPUB at import (`Library/HTMLBook.swift`, reusing `HTMLScanner` and `EPUBPackage`). Split into chapters at AO3's chapter headings, else at the biggest heading used more than once; those become the contents. Pictures stored in the page become image files. Nothing can go online: scripts, frames and players are removed, remote pictures become a "Picture (online)" link, CSS `url()`/`@import` are stripped, and each chapter carries a Content-Security-Policy. |
| Opens .mobi and .azw3 | Turned into an EPUB at import (`Library/Mobi/`); the library stores and opens the EPUB. `MobiFile.swift` reads the container and picks the layout, `Mobi6Book.swift` handles classic MOBI (one HTML document, `filepos` links), `KF8Book.swift` the newer Kindle format (skeleton/fragment indexes, `kindle:` URLs, CSS flows, fonts, NCX contents), `EPUBPackage.swift` + `ZipWriter.swift` write the EPUB. Joint files use their KF8 half, falling back to MOBI 6. Refuses DRM and HUFF/CDIC compression with a message. KF8 tests use the [Standard Ebooks edition of *The Time Machine*](THIRD-PARTY-NOTICES.md#test-fixtures) (`KoiosTests/Fixtures/the-time-machine.azw3`). |
| Import by copying into Koios storage | `Library/BookImporter.swift` → `copyIntoLibrary`. Files land in Application Support/Koios/Books. |
| Offer to delete an unconverted original after confirmation and a fresh byte comparison | Picker opens in place (`Views/DocumentPicker.swift`, `asCopy: false`); dialog in `Views/LibraryView.swift`; delete via `NSFileCoordinator` in `BookImporter.deleteOriginal`. Providers that refuse get a clear message. |
| Remove from library, warn when Koios holds the only copy | `LibraryStore.holdsOnlyCopy` checks a bookmark to the original; swipe or long-press a book. |
| Save and restore reading position | `ReaderView` → `LibraryStore.savePosition`, saved on every page change, so a force-quit loses nothing. |
| Dark, warm and light | `Theme/AppTheme.swift`; switch from the library toolbar or the EPUB reader's "Aa" panel. Comics always read on black. |
| EPUB chapter list and text settings | `Reader/TableOfContentsView.swift`, `Reader/ReadingSettingsView.swift`, `Reader/ReadingSettings.swift` (see EPUB reader below). |
| DRM message instead of a crash | `Library/DRMDetector.swift` (Adobe ADEPT, LCP, FairPlay, non-font encryption). Checked at import and again when opening. |
| Runs on iPhone and iPad | `TARGETED_DEVICE_FAMILY: 1,2`. |

## Comic reader

- **RAR:** pages are extracted in one forward pass into Caches/Koios/Pages/&lt;book id&gt;/ (`ComicArchive.extractRAR`). Extracting page by page would decompress everything before each page again in a solid RAR. The cache keeps the 3 most recently opened books; iOS may purge it, and the next open re-extracts.
- **ZIP:** pages are read straight from the archive through `ZipIndex` (up to 256 MB per page).
- **Layouts** (top bar menu, remembered for all comics):
  - **Fit Page:** one page at a time on black. Edge taps or swipes turn pages, center tap shows the controls, double-tap or pinch to zoom, arrow keys on iPad.
  - **Fit Width:** like Fit Page, but each page fills the screen width; scroll down within the page.
  - **Vertical Scroll:** pages edge to edge at full width, as one strip that zooms as a whole: pinch anywhere (up to 4×) and pan around while zoomed; double-tap to zoom in around a spot or back out. Built on a zooming scroll view with page views reused as you scroll (`ScrollComicViewController`).
- **Page slider:** at the bottom of the comic controls in every layout. Drag to any page; the jump happens on release (`ComicReaderViewController.go(to:)`, reached from SwiftUI through `ComicReaderHandle`).
- **Known limits:** double-page spreads in portrait stay small; controls show when a comic opens; no right-to-left manga mode; CBR titles use the file name.

## EPUB reader

- **Contents (list button):** `Reader/TableOfContentsView.swift` lists the book's chapters, nested ones indented; tap to jump. Books without a table of contents list their sections.
- **Reading settings ("Aa" button):** `Reader/ReadingSettingsView.swift`, a half-height sheet so changes show live on the page. Theme, font size (75–250%), font (eight iOS fonts or the book's own), line spacing, paragraph spacing, alignment, margins. `Reader/ReadingSettings.swift` stores them as JSON in AppStorage, remembered for all books, and turns them into Readium `EPUBPreferences`.
- Readium only applies line spacing, paragraph spacing and alignment with the book's own CSS (publisher styles) off. Changing any of them flips the "Book's spacing and alignment" switch off; turning it on restores the book's design.
- SwiftUI has its own `Link` and `TextAlignment`, so files that import Readium write `ReadiumShared.Link` and `ReadiumNavigator.TextAlignment`.
- **Page fixes** (`Reader/ReaderStyleFixes.swift`, injected through `navigator(_:setupUserScripts:)`):
  - Long words wrap (`overflow-wrap: break-word`). ReadiumCSS only breaks them for CJK, so an unbroken "NopeNopeNope…" spilled into the next pages' columns.
  - Table header rows are not sticky; sticky headers drew blank inside Readium's columns.
  - A table wider than the page gets the `koios-tight` class (checked again on resize): hyphenation, less cell padding, no hanging indent. Tables that fit are left alone, because squeezing every table starved columns on the iPad mini.
- **Full-screen tables:** a squeezed table's caption says "Tap to open". A tap in the middle 40% of the page (the outer 30% each side still turns pages) opens the table in `Reader/TableViewController.swift`: a separate web view with JavaScript off and no base URL, the book's CSS plus Koios's, a sticky header and the reader's theme. It gets the same blocking list as the reader, and a Content-Security-Policy of its own. Readium sees taps as pointer events, so the script cancels the pointerup to stop the controls toggling too.
- **Offline pages** (`Reader/PageNetworkBlock.swift`): a book's pages can't load anything from the web. Before 2026-12-06 they could: a probe EPUB opened in the simulator sent 20 requests to a logging server (remote stylesheets, pictures, a font, frames, script files, and the book's own script calling `fetch`, `XMLHttpRequest`, `WebSocket` and `sendBeacon`); with the block it sends none. This covers every EPUB, including the ones made from Kindle books (their markup is copied across, scripts and stylesheet links included) and saved web pages (already cleaned at import).
  - How: a WebKit content rule list (`WKContentRuleList`) that blocks every address and lets back in only `readium:` (how Readium serves the book), `data:`, `blob:` and `about:`. WebKit checks it before any request, whatever asked for it. It is added to each chapter's web view in `navigator(_:setupUserScripts:)`, and to the table viewer.
  - Compiling the list is asynchronous, so `ReaderView` waits for `PageNetworkBlock.prepare()` before it opens a book. If the list can't be made, the book doesn't open and an error shows instead: never a book without the block.
  - WebKit's pattern syntax has no `a|b`: `^(readium|data):` fails to compile (WKErrorDomain error 6), so each scheme has its own rule.
  - Tapped links still work: Readium cancels the navigation and passes the address to iOS, which opens the browser.
  - **A book's own scripts are not stopped.** Readium drives each page with scripts it injects into it. Turning page JavaScript off (`allowsContentJavaScript`) also stopped an injected script in a test web view, and Readium creates the web views anyway; a Content-Security-Policy injected at document start did not stop the probe's script. So a book script can change its own page, with no way to send anything out.
  - To test by hand: an EPUB whose chapter points at `http://127.0.0.1:<port>/…` and a small server that logs requests; open the book in the simulator and read the log. `KoiosTests/PageNetworkBlockTests.swift` does the same in a web view, with an unprotected run as the control.

## PDF reader

- PDFs open in the comic pager (`Comics/`), so they get the same three layouts, zoom, page slider and position restore. `ComicArchive` lists the pages; `ComicPageSource.renderPDFPage` renders each one with PDFKit, on white, when the pager needs it.
- Pages render at most 4096 px on the long side (`ComicPageSource.maxPDFPixelSize`, about 50 MB per page in memory), so text softens when zoomed past about 1.5× on a big iPad.
- PDFs with only an owner password (print or copy limits) open; ones that need a password to open are refused at import.
- **Book PDFs vs comic PDFs:** when a PDF opens, `PDFNavigation.isTextPDF` samples up to 8 pages for text. Mostly text = a book PDF; mostly pictures = a comic PDF (scans count as comics unless they have an OCR text layer).
  - Comic PDFs read like CBZ/CBR: on black, sharing the comics' layout setting. They get Contents only if the PDF lists chapters (some omnibuses list issues).
  - Book PDFs read on the theme's page colour (warm, light, dark), remember their own layout (starting at Fit Width), and get **Contents** and **Search** in the top bar.
- **Contents** (`PDFContentsView`): the PDF's outline, nested, with page numbers; tap to jump. Both ways PDFs point at a page are read (a destination, or a "go to" link action).
- **Search** (`PDFSearchView`): searches every page's text as you type, ignoring case and accents, and lists matches with page number and the line around them; tap to jump. Up to 500 matches. Pages are pictures, so the match isn't highlighted on the page.
- Book PDFs support text selection in PDFKit. Comic PDFs use the image pager.

## iPhone Duo (foldable) and other resizes

Checked in the iPhone Duo simulator only (iOS 27.1 and 27.2, December 2026), in all three postures; not on a real Duo.

- **Two screens.** Closed, the outer screen is 466 × 678 points, upright, compact width: the side menu slides in over the library, as on any iPhone. Open and half-open both use the inner screen, 951 × 669 points, sideways, regular width: the side menu is always there, as on iPad. Koios fills both; nothing is letterboxed (`UIRequiresFullScreen` isn't set, and shouldn't be).
- **The column down the right edge.** Both screens keep a strip about 85 points wide on the right for the camera, clock and Wi-Fi. iOS reports it as a right-hand safe-area inset that is there in every posture, not only sideways. SwiftUI screens (library, sheets, alerts, the reader's bars) stay clear of it on their own. The three readers are UIKit, so each adds its page view with `addSubviewInsideHorizontalSafeArea` (`Reader/SafeAreaPinning.swift`): full height, but only as wide as the safe area, with the reader's background filling the strip. For EPUBs that background is Readium's own page colour (`AppTheme.readiumPageBackground`), so the strip and the page look like one sheet. The same code keeps pages clear of the Dynamic Island on a phone held sideways.
- **The library keeps its state through a fold.** Folding switches between compact and regular width. `LibraryView.body` is one layout for both, so the library pages stay the same views; when each width had its own `if` branch, a fold rebuilt them and dropped things like Select mode.
- **EPUBs keep their place through a fold.** Readium doesn't: going between an upright and a sideways screen makes it reload the chapter (its "auto" two-page setting flips with the screen's shape), and that can leave the book on the chapter's first page, or a page back. `ReaderViewController` ("Resizing while in front") remembers the place when its size changes, waits for the size to settle, goes back, and saves nothing in between. It keeps that same place until a page is turned, so folding and unfolding again returns to the very same page. This also covers turning the device and resizing an iPad window. Comics and PDFs go by page number and kept their page without help.
  - **The place is the first words on the page, not only a fraction.** Readium's place is a fraction of the chapter, and the same fraction falls a paragraph away once the page has a new shape. So after each page turn a small page script (`firstWordsScript`) notes the first words on the page, and after a resize the reader goes to the page those words are on (Readium's text-quote jump). The fraction is the fallback: pages that start with a picture, right-to-left and vertical books, and any time the words can't be found.
- **Known limits.**
  - The page after a fold holds the first words of the page before it, but those words are usually not at the top: pages break in different places on a different screen. Where the reader falls back to the fraction (see above), the page can start up to a paragraph or so off. The return from the background (app switcher) still goes by fraction only.
  - Folding in the first quarter second after a page turn, before the first words have been noted, also falls back to the fraction.
  - Unfolding in the moment a book is closing (book opened on the inner screen, folded, closed on the outer screen, unfolded at once) can leave the library drawn sideways on the inner screen. Folding and unfolding again puts it right. This was there before the Duo work and happens only within the close animation.
  - If the slide-over menu is showing on the outer screen when the Duo is unfolded, it shows again the next time the Duo is closed.
  - Highlights, notes and the reading-settings sheet were not checked through a fold.
  - Edge taps and swipes don't turn EPUB pages in the simulator; the arrow keys do, which is how the page turns were tested.
- **Testing a fold.** The iOS Simulator tool's `set_posture` moves the hinge (closed, half_open, open). `xcrun simctl io <udid> screenshot --display=1` captures the outer screen and `--display=3` the inner one; without `--display`, simctl refuses on a Duo.

## Updating a book from a newer file

Made for AO3 works in progress: download the work again after new chapters, share or import it, and Koios offers to update the book you already have.

- At import, `LibraryStore.bookToUpdate` looks for a book of the same format that matches either way (`Library/ReimportMatch.swift`):
  - **File name**, ignoring case, accents, underscores and punctuation ("The_Tower.epub" = "The Tower.epub"). The new file may carry a copy number it picked up in Downloads ("Work-1.epub", "Work (2).epub", "Work 2.epub"); only the new file's number is ignored, so "Vol 1" and "Vol 2" never match. After an update the book keeps the name without the number, so the third download ("Work 3.epub") still matches.
  - **EPUB title and authors** from inside the file (`WorkIdentity`, stored on the book), whatever the file is called. Books from before this are read once, at launch or at the next EPUB import.
- A file byte-for-byte identical to a book already in Koios, under any name, is never added again: Koios says it's already there (a shared file opens that book instead). Checked first, for every format (`LibraryStore.identicalBook`).
- If a matching book's contents differ, Koios asks **Update** (the default), **Keep Both** or **Cancel**.
- At launch, files in the Books folder that no book points to (a copy left by an update question the app was closed on) are deleted (`LibraryStore.removeStrayFiles`).
- **Update** points the book at the new file and deletes Koios's previous copy. The title (so a rename sticks), reading position, status, folder and custom cover are kept; an automatic cover is made again. A book marked Read stays Read.
- Sharing a file to Koios while a book is open closes the reader first, so the open file is never replaced under it.

## Recent lists and search

- Each Recent row's title opens the whole list (`RecentListScreen`), newest first, with when each book was opened, finished or added.
- The search field on every library screen searches the whole library: folder names, book titles, EPUB authors and file names. Every word must match; case, accents and punctuation are ignored. Results show which folder each book is in. Search ignores the Show filter, so a book outside a series still turns up under Show › Series.

## Library: status, Show filter, series, folders

- **Reading status** (`Models/ReadingStatus.swift`): Reading, Read, DNF and Awaiting Updates. Awaiting Updates is set by hand only; Koios never checks AO3. Never delete a case: older entries in `library.json` must still decode, and a build without a new case refuses the library, so never install an older build over a newer library.
- **Show menu** (`LibraryFilter` in `Library/LibraryOrder.swift`): one kind (All, Books, Comics, Series) or one status (Finished, Awaiting Updates). Folder rows count only the books the filter shows, or say "None shown".
- **Series:** read from the files' metadata; numbered titles that look like a series are offered as suggestions to confirm, never grouped silently. Series can be renamed, merged, reordered, ungrouped, renumbered, and moved into a folder with **Move Series to…**.

## Compatibility with older audiobook libraries

This release has no audiobook player. It keeps the data model so readers can recover older libraries.

- Declares no `audio` background mode and claims no audio file types.
- Refuses audio files, folders of tracks and zipped audiobooks with a message.
- Keeps audiobooks already in a library from an earlier build: listed, exportable and removable, with the listening place saved, but not playable. The `Book.Format` audio cases and `ReadingPosition.audioTime` must stay for this.
- Does not restore audiobooks from a backup; it names the ones it skipped. Keep the export if it contains audio.

## Export

- **Export** in a book's long-press menu, **Export Series** on a series shelf or series screen, **Export** on a folder, and **Export Library** / **Export This Folder** in the library menu. Each offers:
  - **Share…**: the share sheet (AirDrop, Save to Files, Mail, other apps). A folder or series goes as one .zip.
  - **Export to Files…**: the Files picker, for any location including USB drives and connected servers. A folder stays a folder, subfolders included.
- Library, folder and series exports come in two kinds:
  - **With reading status, places and series:** adds `Koios Backup.json` (and a `Koios Backup Covers` folder for custom covers), so importing the export restores the library.
  - **Books only:** just the files. A single book is always just the file.
- Files are named after the book's title in Koios ("The Tower.epub"), with "(2)" added when two titles clash in one folder; a series export names them "1 - Title" by series number. Koios's own copies are never moved or changed.
- `Library/BookExporter.swift` stages each export in a temporary folder (hard links, so even a large library costs no space) and deletes it when the sheet closes.

## Deleting the entire library

- **Delete Entire Library…** is near the bottom of the library side menu (`Views/DeleteLibraryAlerts.swift`, `LibraryStore.deleteEverything`). It asks up to three times:
  1. **Delete your entire library?** No stops.
  2. **Export your library first?** Yes opens the Files picker with a full export (reading data included); the library is deleted only after Save reports the copy written. Cancelling deletes nothing.
  3. Without an export, **This can't be undone**, then **Yes, Delete Everything**.
- Deletes every file in Books (strays too), covers, cached comic pages, folders, series, statuses and places. Reading settings, sort and filter stay (the filter resets to All so the empty library shows its restore hint).
- The Files picker closes its sheet before it reports Save, so the decision is made in its callback, not in the sheet's `onDismiss`.

## Restoring an export

- Importing an export folder or .zip that holds `Koios Backup.json` restores its folders, statuses, places, series, dates and custom covers (`restore(from:into:)` in `Library/LibraryStore.swift`). The format and its limits are in `Library/KoiosBackup.swift`.
- Merging into an existing library: the newest reading place wins; status and series only fill gaps (a series the user emptied on purpose stays empty).
- Duplicates are never kept twice. If the export and the library hold versions of the same work, the one with more EPUB chapters wins, otherwise the larger file; a tie keeps the book already there. No question is asked.
- The backup is untrusted input: version checked first, size and count limits, and any path that leaves the export folder or passes through a symlink is refused.

## Importing .zip files

- A .zip from Files, the share sheet or AirDrop is unpacked into a temporary folder (`Library/ZipUnpacker.swift`) and then:
  - holds `Koios Backup.json` → restored as above;
  - holds books → each imported, keeping the zip's folders;
  - holds only images → one comic (CBZ).
- Unpacking refuses `..`, absolute paths and symlinks, skips `__MACOSX`, `._*` and `.DS_Store`, and stops at 10,000 entries, 4 GB per file, 8 GB in all or 32 folders deep. Sizes are counted from the bytes actually written, not the sizes the zip claims.

## Reading-position format

`ReadingPosition` in `Models/Book.swift`, kept close to what later sync needs:

- CBR, CBZ and PDF: `page` (1-based) and `pageCount`; `locatorJSON` is nil.
- EPUB: `locatorJSON` (the full Readium locator) plus `progression`, overall progress 0–1, which KOReader-style sync will map from.

`Book.Format.importable` is the single list of accepted formats. Never delete a `Book.Format` case: existing `library.json` entries must still decode.

## Testing the DRM check

Make a fake DRM EPUB from any DRM-free one:

```bash
mkdir -p /tmp/drm/META-INF && cd /tmp/drm
cp ~/path/to/any-book.epub drm-test.epub
echo '<rights/>' > META-INF/rights.xml
zip drm-test.epub META-INF/rights.xml
```

Importing it should show the DRM message. Also import a DRM-free EPUB whose `META-INF/encryption.xml` only obfuscates fonts (`unzip -l book.epub | grep encryption` finds candidates); it must still open.
