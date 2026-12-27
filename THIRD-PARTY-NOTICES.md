# Third-party notices

The original Koios code is distributed under the [MIT license](LICENSE). Third-party libraries, fonts and fixture content retain their respective terms. Keep the notice files in source distributions and in the application bundle. The library side menu opens **Licenses**.

## Software included in the app

The [package lockfile](Koios.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) records exact source revisions. See the following texts in [Koios/Resources/Licenses](Koios/Resources/Licenses).

| Component | Locked version | Bundled notice |
| --- | --- | --- |
| Readium Swift Toolkit | 3.11.0 | License-Readium.txt |
| Readium EPUB navigator scripts | Readium 3.11.0 | License-ReadiumScripts.txt |
| SwiftSoup | 2.14.3 | License-SwiftSoup.txt |
| Fuzi (Readium fork) | 4.0.1 | License-Fuzi.txt |
| ZIPFoundation (Readium fork) | 3.0.1 | License-ZIPFoundation.txt |
| Zip and bundled MiniZip | 2.1.2 | License-Zip.txt and License-Minizip.txt |
| DifferenceKit | 1.3.0 | License-DifferenceKit.txt |
| CryptoSwift | 1.10.0 | License-CryptoSwift.txt |
| Unrar.swift and UnRAR | 7216007a38ac122dbdeae26cfdaf7f10775c868f | License-UnrarSwift.txt, License-UnRAR.txt and License-UnRARAcknowledgments.txt |

GCDWebServer 4.0.1 and SQLite.swift 0.17.0 are also resolved by SwiftPM. Neither appears in the tested Koios target dependency graph. Recheck notices before adding new Readium products.

## Readium navigator

[Script notices](Koios/Resources/Licenses/License-ReadiumScripts.txt) cover the [vendored Hypothes.is client](https://github.com/hypothesis/client/blob/v1.1763.0/LICENSE) and all 92 runtime package entries from Readium’s [pnpm lockfile](https://github.com/readium/swift-toolkit/blob/d82f44f4f05d87add9e22a8b75abbd61dce745dd/Sources/Navigator/EPUB/Scripts/pnpm-lock.yaml). Identical notices are grouped. This is a conservative inventory, since bundling can remove unused code. The [approx-string-match 1.1.0 manifest](https://github.com/robertknight/approx-string-match-js/blob/v1.1.0/package.json) identifies MIT but the package did not include a license file. Its notice is explicitly sourced from the same author’s [v2.0.3 release](https://github.com/robertknight/approx-string-match-js/blob/8f8c256b308edbc28bfc2c9c990bd8b3266dba8c/LICENSE). The installed code remains at 1.1.0.

## UnRAR

The Swift wrapper and UnRAR have separate licenses. Koios reads RAR-based comic archives through the [pinned wrapper](https://github.com/mtgto/Unrar.swift/tree/7216007a38ac122dbdeae26cfdaf7f10775c868f). UnRAR restricts reuse and has separate terms from the MIT-licensed Swift wrapper. The project includes a modified local copy in Packages/Unrar. Its app-only build uses RAR_NOCRYPT and retains protected-entry detection. Upstream password APIs are outside this app’s supported feature set. Preserve the original upstream licenses, source comment and additional UnRAR paragraph in LICENSE. Retain the [acknowledgments](Koios/Resources/Licenses/License-UnRARAcknowledgments.txt), including the Intel Slicing-by-8 copyright, conditions and disclaimer from [acknow.txt](https://github.com/mtgto/Unrar.swift/blob/7216007a38ac122dbdeae26cfdaf7f10775c868f/Sources/Cunrar/acknow.txt). SwiftPM excludes that file from its target, so Koios bundles it separately. The same UnRAR paragraph appears in the [archive reader source](Koios/Comics/ComicArchive.swift). The following paragraph is reproduced from the [bundled license](Koios/Resources/Licenses/License-UnRAR.txt).

```text
UnRAR source code may be used in any software to handle
      RAR archives without limitations free of charge, but cannot be
      used to develop RAR (WinRAR) compatible archiver and to
      re-create RAR compression algorithm, which is proprietary.
      Distribution of modified UnRAR source code in separate form
      or as a part of other software is permitted, provided that
      full text of this paragraph, starting from "UnRAR source code"
      words, is included in license, or in documentation if license
      is not available, and in source code comments of resulting package.
```

## Fonts and test materials

The [bundled fonts](Koios/Resources/Fonts) include Atkinson Hyperlegible and Lexend with their SIL Open Font License texts. Readium supplies OpenDyslexic, Accessible DfA and iA Writer Duospace. Their notices are in License-OpenDyslexic.txt, License-AccessibleDfA.txt and License-iAWriterDuospace.txt.

## Test fixtures

The [fixtures](KoiosTests/Fixtures) belong to the test target only. Keep them separate from commercial app content, advertising and screenshots.

- `identity.epub` and `identity-updated.epub` are small metadata examples for [reimport matching](KoiosTests/ReimportMatchTests.swift). They contain matching book metadata and the second adds a short test chapter.
- `outlined.pdf` is a hand-written navigation sample documented in [PDFNavigationTests.swift](KoiosTests/PDFNavigationTests.swift). `deflated.zip` contains repeated test text and a binary test payload used in [ZipImportTests.swift](KoiosTests/ZipImportTests.swift).
- `the-time-machine.azw3` is a test copy of the [Standard Ebooks edition](https://standardebooks.org/ebooks/h-g-wells/the-time-machine) of H. G. Wells’s *The Time Machine* (1895). The [edition colophon](https://github.com/standardebooks/h-g-wells_the-time-machine/blob/9fd22d612e6ed35cd07a8ed5e3ccdc4856c05088/src/epub/text/colophon.xhtml) credits Paul Cézanne’s *The Black Marble Clock* (circa 1870) as the cover source. The [rights statement](https://github.com/standardebooks/h-g-wells_the-time-machine/blob/9fd22d612e6ed35cd07a8ed5e3ccdc4856c05088/src/epub/content.opf) dedicates the producers’ contributions under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The publisher believes the source text and artwork are in the US public domain and advises checking local rights elsewhere. The Koios MIT license does not cover this edition.

The fixture SHA-256 is `6c0f820dd9ac91bd6c7a727936e02d43efcd0212f102225df4b610baf6b581af`. Its embedded timestamp matches the [August 4, 2026 revision](https://github.com/standardebooks/h-g-wells_the-time-machine/commit/9fd22d612e6ed35cd07a8ed5e3ccdc4856c05088). The publisher’s newer AZW3 differs. The timestamp and matching artwork support the edition identification, but the exact historical binary has not been independently authenticated.


## MiniZip

The modified crypt.h inherited from the Zip package includes Info-ZIP code. Its [bundled acknowledgment](Koios/Resources/Licenses/License-Minizip.txt) includes the [Info-ZIP license](https://raw.githubusercontent.com/madler/unzip/master/LICENSE).
