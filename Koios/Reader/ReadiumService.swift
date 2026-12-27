import Foundation
import ReadiumShared
import ReadiumStreamer

enum ReaderError: LocalizedError {
    case drmProtected
    case invalidURL
    case cannotOpen(String)

    var errorDescription: String? {
        switch self {
        case .drmProtected:
            return "This file is DRM-protected and can't be opened."
        case .invalidURL:
            return "Koios couldn't find this file in its library."
        case let .cannotOpen(detail):
            return "This file couldn't be opened. \(detail)"
        }
    }
}

/// Native publication parsing happens outside WebKit's content rules.
/// Local files use Readium's file asset handler and never need HTTP.
struct OfflinePublicationClient: HTTPClient {
    func stream(
        request: HTTPRequestConvertible,
        consume: @escaping (Data, Double?) -> HTTPResult<Void>
    ) async -> HTTPResult<HTTPResponse> {
        .failure(.offline(nil))
    }
}

/// Shared Readium setup. Readium renders EPUB only; CBR and CBZ open in
/// Koios's own comic pager (`Comics/`). Readium is also used at import to read
/// a CBZ's title from ComicInfo.xml (it can't open RAR, so CBR keeps its file name).
@MainActor
final class ReadiumService {
    static let shared = ReadiumService()

    private let httpClient: HTTPClient
    private let assetRetriever: AssetRetriever
    private let publicationOpener: PublicationOpener

    private init() {
        httpClient = OfflinePublicationClient()
        assetRetriever = AssetRetriever(httpClient: httpClient)
        publicationOpener = PublicationOpener(
            parser: DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: assetRetriever,
                pdfFactory: DefaultPDFDocumentFactory()
            ),
            // No DRM support on purpose: protected files get a clear message.
            contentProtections: []
        )
    }

    func open(_ url: URL) async throws -> Publication {
        guard let fileURL = url.fileURL else { throw ReaderError.invalidURL }

        let asset: Asset
        switch await assetRetriever.retrieve(url: fileURL) {
        case let .success(retrieved):
            asset = retrieved
        case let .failure(error):
            throw ReaderError.cannotOpen("(\(String(describing: error)))")
        }

        switch await publicationOpener.open(asset: asset, allowUserInteraction: false, sender: nil) {
        case let .success(publication):
            return publication
        case let .failure(error):
            throw ReaderError.cannotOpen("(\(String(describing: error)))")
        }
    }

    /// Title from the file's metadata (EPUB OPF or CBZ ComicInfo.xml), if any.
    func title(of url: URL) async -> String? {
        guard let publication = try? await open(url) else { return nil }
        defer { publication.close() }
        guard let title = publication.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }
        return title
    }
}
