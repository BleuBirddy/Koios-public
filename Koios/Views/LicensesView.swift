import SwiftUI

/// One piece of other people's work that ships inside Koios, and the file
/// holding its license.
///
/// Why this exists: most of these licenses let Koios use the work only if
/// their text travels with the app (Readium's BSD license says so for
/// binary copies; the font licenses say so for bundled fonts; unrar asks
/// for one paragraph in the documentation). The texts are the projects'
/// own notices in `Resources/Licenses`. Some files group notices with
/// the same license text. See THIRD-PARTY-NOTICES.md for sources.
///
/// Add an entry when a package or font is added, and remove it when one
/// goes. `LicensesTests` fails if an entry's file is missing from the app.
struct LicenseEntry: Identifiable, Hashable {
    let name: String
    /// What Koios uses it for, in a few words.
    let use: String
    /// The license's short name, shown under the title.
    let license: String
    /// A text file in the app bundle, without ".txt".
    let file: String

    var id: String { name }

    /// The license text, or nil if the file isn't in the app.
    var text: String? {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The text with each paragraph's lines joined, for a phone screen.
    ///
    /// Why: the files are wrapped by hand at about 75 letters a line. A
    /// phone fits about 50, so every line would break again in the middle
    /// and read like a ragged poem. Only line breaks and spaces change,
    /// never a word (`LicensesTests` checks that for every file).
    ///
    /// A line is joined to the one before it only when that line was long
    /// enough to have been wrapped; headings, copyright lines, list items
    /// and drawn rules stay on their own lines.
    var displayText: String? {
        guard let text else { return nil }
        var lines: [String] = []
        var previousWasWrapped = false
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let isProse = line.contains(where: \.isLetter) && !line.contains("**") && !line.contains("~~")
            let startsItem = line.range(of: #"^(\d+\.|[-*\u{2022}]|\(?[a-z0-9]\))\s"#, options: .regularExpression) != nil
            if previousWasWrapped, isProse, !startsItem {
                lines[lines.count - 1] += " " + line
            } else {
                lines.append(line)
            }
            previousWasWrapped = isProse && raw.count >= 45
        }
        return lines.joined(separator: "\n")
    }

    /// Code and acknowledgments for the reader and archive libraries.
    static let code: [LicenseEntry] = [
        LicenseEntry(name: "Readium Swift Toolkit", use: "Opens and shows EPUB books", license: "BSD 3-Clause", file: "License-Readium"),
        LicenseEntry(name: "Readium scripts", use: "Handles text selection and layout", license: "Various licenses", file: "License-ReadiumScripts"),
        LicenseEntry(name: "SwiftSoup", use: "Reads HTML, for Readium", license: "MIT", file: "License-SwiftSoup"),
        LicenseEntry(name: "Fuzi", use: "Reads XML, for Readium", license: "MIT", file: "License-Fuzi"),
        LicenseEntry(name: "ZIPFoundation", use: "Opens ZIP files, for Readium", license: "MIT", file: "License-ZIPFoundation"),
        LicenseEntry(name: "Zip", use: "Opens ZIP files, for Readium", license: "MIT", file: "License-Zip"),
        LicenseEntry(name: "MiniZip", use: "Part of Zip", license: "zlib", file: "License-Minizip"),
        LicenseEntry(name: "CryptoSwift", use: "Reads fonts scrambled inside EPUBs, for Readium", license: "zlib-style", file: "License-CryptoSwift"),
        LicenseEntry(name: "DifferenceKit", use: "Updates lists, for Readium", license: "Apache 2.0", file: "License-DifferenceKit"),
        LicenseEntry(name: "UnRAR", use: "Opens CBR comics", license: "UnRAR license", file: "License-UnRAR"),
        LicenseEntry(name: "UnRAR acknowledgments", use: "Includes Intel CRC32 code", license: "BSD", file: "License-UnRARAcknowledgments"),
        LicenseEntry(name: "Unrar.swift", use: "Lets Swift call UnRAR", license: "MIT", file: "License-UnrarSwift"),
    ]

    /// Fonts in the app: two Koios bundles itself, three that come with Readium.
    static let fonts: [LicenseEntry] = [
        LicenseEntry(name: "Atkinson Hyperlegible", use: "Reader font", license: "SIL Open Font License 1.1", file: "AtkinsonHyperlegible-OFL"),
        LicenseEntry(name: "Lexend", use: "Reader font", license: "SIL Open Font License 1.1", file: "Lexend-OFL"),
        LicenseEntry(name: "OpenDyslexic", use: "Reader font, from Readium", license: "Bitstream Vera license and CC BY 3.0", file: "License-OpenDyslexic"),
        LicenseEntry(name: "Accessible DfA", use: "Comes with Readium", license: "SIL Open Font License 1.1", file: "License-AccessibleDfA"),
        LicenseEntry(name: "iA Writer Duospace", use: "Comes with Readium", license: "SIL Open Font License 1.1", file: "License-iAWriterDuospace"),
    ]

    static let all = code + fonts
}

/// The Licenses page: a list of what Koios is built with; tap one to read
/// its license. Opened from the bottom of the side menu.
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(LicenseEntry.code) { row($0) }
                } header: {
                    Text("Code")
                } footer: {
                    Text("Koios uses these third-party projects. Thank you to the people who made them.")
                }
                .themedRow()
                Section("Fonts") {
                    ForEach(LicenseEntry.fonts) { row($0) }
                }
                .themedRow()
            }
            .themedSheet()
            .navigationTitle("Licenses")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: LicenseEntry.self) { LicenseTextView(entry: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ entry: LicenseEntry) -> some View {
        NavigationLink(value: entry) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text("\(entry.use) \u{00B7} \(entry.license)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One license, in its authors' words (see `LicenseEntry.displayText`).
private struct LicenseTextView: View {
    let entry: LicenseEntry

    var body: some View {
        ScrollView {
            Text(entry.displayText ?? "This license text is missing from the app.")
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .themedSheet()
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
