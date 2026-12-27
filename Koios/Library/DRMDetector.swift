import Foundation

/// Detects DRM-protected EPUBs before they reach the renderer, so Koios can show
/// a clear message instead of a crash or a blank page.
///
/// Checks, in order:
/// - `META-INF/rights.xml`   → Adobe ADEPT (library / store EPUBs from .acsm files)
/// - `META-INF/license.lcpl` → Readium LCP
/// - `META-INF/sinf.xml`     → Apple FairPlay (Apple Books purchases)
/// - `META-INF/encryption.xml` listing any algorithm other than font obfuscation.
///   Plenty of DRM-free EPUBs ship an encryption.xml that only obfuscates fonts;
///   those must still open.
enum DRMDetector {
    private static let fontObfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC",
    ]

    private static let drmMarkerFiles = [
        "META-INF/rights.xml",
        "META-INF/license.lcpl",
        "META-INF/sinf.xml",
    ]

    static func isProtected(epubAt url: URL) throws -> Bool {
        try isProtected(ZipIndex(url: url))
    }

    static func isProtected(_ zip: ZipIndex) throws -> Bool {
        for marker in drmMarkerFiles where zip.entry(at: marker) != nil {
            return true
        }

        guard let entry = zip.entry(at: "META-INF/encryption.xml") else {
            return false
        }
        let data = try zip.contents(of: entry)
        let algorithms = EncryptionAlgorithmCollector.algorithms(in: data)
        return algorithms.contains { !fontObfuscationAlgorithms.contains($0) }
    }
}

/// Collects the `Algorithm` attribute of every `EncryptionMethod` element.
private final class EncryptionAlgorithmCollector: NSObject, XMLParserDelegate {
    private var algorithms: [String] = []

    static func algorithms(in data: Data) -> [String] {
        let collector = EncryptionAlgorithmCollector()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = collector
        parser.parse()
        return collector.algorithms
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "EncryptionMethod", let algorithm = attributeDict["Algorithm"] else {
            return
        }
        algorithms.append(algorithm)
    }
}
