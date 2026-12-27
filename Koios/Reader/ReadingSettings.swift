import Foundation
import ReadiumNavigator
import ReadiumShared

/// Fonts offered in the EPUB reader. `original` keeps the book's own font.
///
/// Where each font comes from:
/// - Apple: New York and SF aren't installed under a normal name, so they're
///   reached through WebKit's CSS keywords (`ui-serif`, `system-ui`,
///   `ui-rounded`). Readium leaves names without spaces unquoted, which is
///   what makes the keywords work. Quoted, they'd be treated as missing fonts.
/// - Serif, Sans, Monospace: ship with iOS.
/// - Accessibility: OpenDyslexic ships inside Readium. Atkinson Hyperlegible
///   and Lexend are bundled in `Resources/Fonts` (SIL Open Font License) and
///   declared to Readium in `bundledFontDeclarations`.
///
/// Safe to add cases later. Removing one is safe too: a stored font that no
/// longer exists falls back to the book's font (see `ReadingSettings.init(from:)`).
enum ReaderFont: String, CaseIterable, Codable, Identifiable {
    case original
    // Apple
    case newYork
    case sanFrancisco
    case sfRounded
    // Serif
    case georgia
    case charter
    case iowan
    case palatino
    case athelas
    case baskerville
    case hoefler
    case timesNewRoman
    case cochin
    case superclarendon
    case americanTypewriter
    // Sans
    case avenir
    case helvetica
    case seravek
    case optima
    case gillSans
    case verdana
    case futura
    case trebuchet
    // Monospace
    case courierNew
    // Accessibility
    case atkinsonHyperlegible
    case lexend
    case openDyslexic

    var id: String { rawValue }

    enum Group: String, CaseIterable, Identifiable {
        case original = ""
        case apple = "Apple"
        case serif = "Serif"
        case sans = "Sans Serif"
        case monospace = "Monospace"
        case accessibility = "Accessibility"

        var id: String { rawValue }
        var fonts: [ReaderFont] { ReaderFont.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .original: return .original
        case .newYork, .sanFrancisco, .sfRounded: return .apple
        case .georgia, .charter, .iowan, .palatino, .athelas, .baskerville,
             .hoefler, .timesNewRoman, .cochin, .superclarendon, .americanTypewriter:
            return .serif
        case .avenir, .helvetica, .seravek, .optima, .gillSans, .verdana,
             .futura, .trebuchet:
            return .sans
        case .courierNew: return .monospace
        case .atkinsonHyperlegible, .lexend, .openDyslexic: return .accessibility
        }
    }

    var label: String {
        switch self {
        case .original: return "Book's Font"
        case .newYork: return "New York"
        case .sanFrancisco: return "San Francisco"
        case .sfRounded: return "SF Rounded"
        case .georgia: return "Georgia"
        case .charter: return "Charter"
        case .iowan: return "Iowan"
        case .palatino: return "Palatino"
        case .athelas: return "Athelas"
        case .baskerville: return "Baskerville"
        case .hoefler: return "Hoefler Text"
        case .timesNewRoman: return "Times New Roman"
        case .cochin: return "Cochin"
        case .superclarendon: return "Superclarendon"
        case .americanTypewriter: return "American Typewriter"
        case .avenir: return "Avenir Next"
        case .helvetica: return "Helvetica Neue"
        case .seravek: return "Seravek"
        case .optima: return "Optima"
        case .gillSans: return "Gill Sans"
        case .verdana: return "Verdana"
        case .futura: return "Futura"
        case .trebuchet: return "Trebuchet"
        case .courierNew: return "Courier New"
        case .atkinsonHyperlegible: return "Atkinson Hyperlegible"
        case .lexend: return "Lexend"
        case .openDyslexic: return "OpenDyslexic"
        }
    }

    /// The CSS font-family name Readium injects into the book. Nil = book's font.
    /// These must match the family names iOS registers (or the CSS keyword,
    /// for Apple's fonts), or the web view quietly falls back to its default font.
    var familyName: String? {
        switch self {
        case .original: return nil
        case .newYork: return "ui-serif"
        case .sanFrancisco: return "system-ui"
        case .sfRounded: return "ui-rounded"
        case .georgia: return "Georgia"
        case .charter: return "Charter"
        case .iowan: return "Iowan Old Style"
        case .palatino: return "Palatino"
        case .athelas: return "Athelas"
        case .baskerville: return "Baskerville"
        case .hoefler: return "Hoefler Text"
        case .timesNewRoman: return "Times New Roman"
        case .cochin: return "Cochin"
        case .superclarendon: return "Superclarendon"
        case .americanTypewriter: return "American Typewriter"
        case .avenir: return "Avenir Next"
        case .helvetica: return "Helvetica Neue"
        case .seravek: return "Seravek"
        case .optima: return "Optima"
        case .gillSans: return "Gill Sans"
        case .verdana: return "Verdana"
        case .futura: return "Futura"
        case .trebuchet: return "Trebuchet MS"
        case .courierNew: return "Courier New"
        case .atkinsonHyperlegible: return "Atkinson Hyperlegible"
        case .lexend: return "Lexend"
        case .openDyslexic: return "OpenDyslexic"
        }
    }

    /// Tells Readium where the bundled font files are, so it can serve them to
    /// the book. Passed to the navigator once, in ReaderViewController's init.
    /// A file missing from the bundle is skipped (that font falls back to the
    /// web view's default) instead of crashing.
    static var bundledFontDeclarations: [AnyHTMLFontFamilyDeclaration] {
        func face(_ file: String, _ style: CSSFontStyle, _ weight: CSSFontWeight) -> CSSFontFace? {
            guard let url = Bundle.main.url(forResource: file, withExtension: nil),
                  let fileURL = FileURL(url: url)
            else { return nil }
            return CSSFontFace(file: fileURL, style: style, weight: weight)
        }

        return [
            CSSFontFamilyDeclaration(
                fontFamily: FontFamily(rawValue: "Atkinson Hyperlegible"),
                fontFaces: [
                    face("AtkinsonHyperlegible-Regular.ttf", .normal, .standard(.normal)),
                    face("AtkinsonHyperlegible-Italic.ttf", .italic, .standard(.normal)),
                    face("AtkinsonHyperlegible-Bold.ttf", .normal, .standard(.bold)),
                    face("AtkinsonHyperlegible-BoldItalic.ttf", .italic, .standard(.bold)),
                ].compactMap { $0 }
            ).eraseToAnyHTMLFontFamilyDeclaration(),
            // Variable font: one file covers every weight. No italic file
            // exists, so the web view slants it for italics.
            CSSFontFamilyDeclaration(
                fontFamily: FontFamily(rawValue: "Lexend"),
                fontFaces: [
                    face("Lexend-Variable.ttf", .normal, .variable(100 ... 900)),
                ].compactMap { $0 }
            ).eraseToAnyHTMLFontFamilyDeclaration(),
        ]
    }
}

enum ReaderAlignment: String, CaseIterable, Codable, Identifiable {
    case start
    case justify

    var id: String { rawValue }

    var label: String {
        switch self {
        case .start: return "Left"
        case .justify: return "Justified"
        }
    }
}

/// How many pages sit side by side. Readium's own default is `auto`, which
/// turns into a two-page spread whenever the screen is wide (an iPad turned
/// sideways), with no way out. `one` keeps a single page in every
/// orientation; `two` forces the spread even upright. PDFs use the same
/// choices, stored on their own (see `ComicLayout.pdfColumnsStorageKey`).
enum ReaderColumns: String, CaseIterable, Codable, Identifiable {
    case auto
    case one
    case two

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .one: return "One Page"
        case .two: return "Two Pages"
        }
    }

    /// Wording for the PDF layout menu, where the section title doesn't show
    /// next to each choice.
    var menuLabel: String {
        switch self {
        case .auto: return "Auto (Two When Sideways)"
        case .one: return "One Page"
        case .two: return "Two Pages"
        }
    }

    var readium: ColumnCount {
        switch self {
        case .auto: return .auto
        case .one: return .one
        case .two: return .two
        }
    }
}

/// EPUB text settings, remembered for all books (like the comic layout).
/// Stored as JSON in AppStorage under `storageKey`.
///
/// Why `usesBookLayout` exists: Readium only applies line spacing, paragraph
/// spacing and alignment when the book's own CSS ("publisher styles") is
/// switched off. Font, size and margins work either way. So the settings panel
/// has one switch for "book's own spacing and alignment", and moving any of
/// those sliders turns it off.
struct ReadingSettings: Codable, Equatable {
    static let storageKey = "koios.readingSettings"

    static let fontSizeRange: ClosedRange<Double> = 0.75 ... 2.5
    static let fontSizeStep = 0.1
    static let lineHeightRange: ClosedRange<Double> = 1.0 ... 2.2
    static let paragraphSpacingRange: ClosedRange<Double> = 0 ... 2.0
    /// Multiples of Readium's side margin (20 points on a phone, up to 50 on
    /// a wide iPad). 0% is no margin at all, the lowest Readium accepts: Jey
    /// asked for margins as narrow as they go. (Was 50%.)
    static let pageMarginsRange: ClosedRange<Double> = 0 ... 2.5

    /// 1.0 = the book's size (100%).
    var fontSize: Double = 1.0
    var font: ReaderFont = .original
    var usesBookLayout = true
    var lineHeight: Double = 1.5
    /// In rem (multiples of the base text size).
    var paragraphSpacing: Double = 0.5
    var alignment: ReaderAlignment = .start
    /// 1.0 = Readium's default margins.
    var pageMargins: Double = 1.0
    /// Auto keeps what Koios did before this setting existed.
    var columns: ReaderColumns = .auto

    init() {}

    /// Reads stored JSON; anything missing or unreadable falls back to defaults,
    /// so adding a setting later never resets the others.
    init(json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ReadingSettings.self, from: data)
        else {
            self.init()
            return
        }
        self = decoded
    }

    init(from decoder: Decoder) throws {
        let defaults = ReadingSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = (try? c.decodeIfPresent(Double.self, forKey: .fontSize)) ?? defaults.fontSize
        font = (try? c.decodeIfPresent(ReaderFont.self, forKey: .font)) ?? defaults.font
        usesBookLayout = (try? c.decodeIfPresent(Bool.self, forKey: .usesBookLayout)) ?? defaults.usesBookLayout
        lineHeight = (try? c.decodeIfPresent(Double.self, forKey: .lineHeight)) ?? defaults.lineHeight
        paragraphSpacing = (try? c.decodeIfPresent(Double.self, forKey: .paragraphSpacing)) ?? defaults.paragraphSpacing
        alignment = (try? c.decodeIfPresent(ReaderAlignment.self, forKey: .alignment)) ?? defaults.alignment
        pageMargins = (try? c.decodeIfPresent(Double.self, forKey: .pageMargins)) ?? defaults.pageMargins
        columns = (try? c.decodeIfPresent(ReaderColumns.self, forKey: .columns)) ?? defaults.columns
    }

    var json: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Theme colors plus these settings, as Readium preferences.
    func preferences(theme: AppTheme) -> EPUBPreferences {
        var prefs = theme.readiumPreferences
        prefs.fontSize = fontSize
        prefs.fontFamily = font.familyName.map { FontFamily(rawValue: $0) }
        prefs.pageMargins = pageMargins
        // Works with or without the book's own styles (unlike spacing).
        prefs.columnCount = columns.readium
        prefs.publisherStyles = usesBookLayout
        if !usesBookLayout {
            prefs.lineHeight = lineHeight
            prefs.paragraphSpacing = paragraphSpacing
            // SwiftUI also has a `TextAlignment`, so spell out Readium's.
            prefs.textAlign = alignment == .justify
                ? ReadiumNavigator.TextAlignment.justify
                : ReadiumNavigator.TextAlignment.start
        }
        return prefs
    }
}
