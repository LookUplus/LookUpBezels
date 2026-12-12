import Foundation
import libxml2.HTMLparser
import libxml2.xpath

enum AppleBezels {
    static let page = URL(string: "https://developer.apple.com/design/resources/")!
    static let section = URL(string: "https://developer.apple.com/design/resources/#product-bezels")!
    static let formats: Set<String> = ["dmg", "zip", "psd"]

    static func isAppleHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
    }

    static func downloadURL(_ href: String) -> URL? {
        guard let resolved = URL(string: href, relativeTo: page)?.absoluteURL,
              isAppleHTTPS(resolved), formats.contains(resolved.pathExtension.lowercased()),
              var parts = URLComponents(url: resolved, resolvingAgainstBaseURL: true) else { return nil }
        parts.fragment = nil
        parts.port = nil
        parts.host = parts.host?.lowercased()
        return parts.url
    }
}

enum ProductFamily: String, CaseIterable, Identifiable, Sendable {
    case iPhone, iPad, mac = "Mac", watch = "Apple Watch", display = "显示器", tv = "Apple TV",
         vision = "Apple Vision", other = "其他"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .iPhone: "iphone"
        case .iPad: "ipad"
        case .mac: "macbook"
        case .watch: "applewatch"
        case .display: "display"
        case .tv: "appletv"
        case .vision: "visionpro"
        case .other: "square.on.square"
        }
    }
}

struct BezelProduct: Codable, Identifiable, Equatable, Sendable {
    var name: String
    var assets: [BezelAsset]

    var id: String { name.lowercased() }

    var family: ProductFamily {
        if id.hasPrefix("iphone") { return .iPhone }
        if id.hasPrefix("ipad") { return .iPad }
        if id.hasPrefix("mac") || id.hasPrefix("imac") { return .mac }
        if id.hasPrefix("apple watch") { return .watch }
        if id.contains("display") { return .display }
        if id.hasPrefix("apple tv") { return .tv }
        if id.hasPrefix("apple vision") { return .vision }
        return .other
    }

    var urls: Set<URL> { Set(assets.map(\.url)) }
}

struct BezelAsset: Codable, Equatable, Sendable {
    let url: URL
    var revision: AssetRevision?
}

struct AssetRevision: Codable, Equatable, Sendable {
    let tag: String?
    let modified: String?
    let bytes: Int64?

    init(tag: String?, modified: String?, bytes: Int64?) {
        self.tag = tag.flatMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = trimmed.hasPrefix("W/") ? String(trimmed.dropFirst(2)) : trimmed
            return normalized.isEmpty ? nil : normalized
        }
        self.modified = modified.flatMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.bytes = bytes
    }

    init?(_ response: HTTPURLResponse) {
        let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
        self.init(tag: response.value(forHTTPHeaderField: "ETag"),
                  modified: response.value(forHTTPHeaderField: "Last-Modified"),
                  bytes: length.flatMap { $0 > 0 ? $0 : nil })
        guard tag != nil || modified != nil || bytes != nil else { return nil }
    }

    func differs(from earlier: Self) -> Bool {
        if let bytes, let oldBytes = earlier.bytes, bytes != oldBytes { return true }
        if let tag, let oldTag = earlier.tag { return tag != oldTag }
        if let modified, let oldModified = earlier.modified { return modified != oldModified }
        return false
    }

    func fillingMissingFields(from earlier: Self?) -> Self {
        Self(tag: tag ?? earlier?.tag, modified: modified ?? earlier?.modified, bytes: bytes ?? earlier?.bytes)
    }
}

enum BezelError: LocalizedError {
    case invalidCatalog
    case http(Int)
    case unexpectedDownload
    case noPhotoshopFiles
    case licenseRequired(AppleLicense)
    case diskImage(String)
    case zip(String)
    case storage(String)

    var errorDescription: String? {
        switch self {
        case .invalidCatalog: "Apple 目录暂时无法解析，已保留上次成功检查的记录。"
        case .http(let status): "Apple 服务器返回 HTTP \(status)。"
        case .unexpectedDownload: "Apple 返回的文件格式或下载地址不符合预期。"
        case .noPhotoshopFiles: "官方资源包中未找到可用的 PSD 文件。"
        case .licenseRequired: "等待确认 Apple 素材许可。"
        case .diskImage(let detail): "无法读取 Apple 磁盘映像。\(detail)"
        case .zip(let detail): "无法读取 Apple ZIP 压缩包。\(detail)"
        case .storage(let detail): "无法读写监控记录。\(detail)"
        }
    }
}

enum CatalogParser {
    static func parse(_ html: Data) throws -> [BezelProduct] {
        let options = Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        guard html.count < Int32.max else { throw BezelError.invalidCatalog }
        let parsed = html.withUnsafeBytes { buffer in
            htmlReadMemory(buffer.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(buffer.count), nil, "UTF-8", options)
        }
        guard let document = parsed else { throw BezelError.invalidCatalog }
        defer { xmlFreeDoc(document) }
        guard let context = xmlXPathNewContext(document) else { throw BezelError.invalidCatalog }
        defer { xmlXPathFreeContext(context) }

        func evaluate(_ path: String, under parent: xmlNodePtr?) -> xmlXPathObjectPtr? {
            context.pointee.node = parent
            return path.withCString { xmlXPathEvalExpression(UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), context) }
        }

        func nodes(_ path: String, under parent: xmlNodePtr? = nil) -> [xmlNodePtr] {
            guard let evaluated = evaluate(path, under: parent) else { return [] }
            defer { xmlXPathFreeObject(evaluated) }
            guard let matches = evaluated.pointee.nodesetval?.pointee, matches.nodeNr > 0, let table = matches.nodeTab else { return [] }
            return (0..<Int(matches.nodeNr)).compactMap { table[$0] }
        }

        func string(_ path: String, under parent: xmlNodePtr) -> String {
            guard let evaluated = evaluate(path, under: parent) else { return "" }
            defer { xmlXPathFreeObject(evaluated) }
            return evaluated.pointee.stringval.map { String(cString: $0) } ?? ""
        }

        let sections = nodes("//section[@id='product-bezels' or h2[normalize-space(.)='Product Bezels']]")
        guard sections.count == 1, let section = sections.first else { throw BezelError.invalidCatalog }
        let cards = nodes(".//*[contains(concat(' ', normalize-space(@class), ' '), ' grid-item ')]", under: section)
        var products: [BezelProduct] = []
        var indexByID: [String: Int] = [:]

        for card in cards {
            let links = nodes(".//a", under: card)
            let name = string("string((.//*[self::h3 or self::h4 or self::h5 or self::h6])[1])", under: card)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !name.isEmpty && links.isEmpty { throw BezelError.invalidCatalog }

            var assets: [BezelAsset] = []
            for link in links {
                let href = string("string(@href)", under: link)
                let label = string("concat(string(.), ' ', @aria-label, ' ', @title)", under: link).lowercased()
                let url = AppleBezels.downloadURL(href)
                guard label.contains("photoshop") || label.contains("psd") || url?.pathExtension.lowercased() == "psd" else { continue }
                guard !name.isEmpty, let url else { throw BezelError.invalidCatalog }
                if !assets.contains(where: { $0.url == url }) { assets.append(BezelAsset(url: url)) }
            }

            guard !assets.isEmpty else { continue }
            let product = BezelProduct(name: name, assets: assets)
            if let index = indexByID[product.id] {
                let existing = products[index].urls
                products[index].assets.append(contentsOf: assets.filter { !existing.contains($0.url) })
            } else {
                indexByID[product.id] = products.count
                products.append(product)
            }
        }

        guard !products.isEmpty else { throw BezelError.invalidCatalog }
        return products
    }

}

struct CatalogScan: Sendable {
    let products: [BezelProduct]
    let failedURLs: Set<URL>
    let unversionedURLs: Set<URL>
}

struct RevisionScan: Sendable {
    let revisions: [URL: AssetRevision]
    let failedURLs: Set<URL>
    let unversionedURLs: Set<URL>
}

private enum RevisionProbe: Sendable {
    case versioned(AssetRevision)
    case unversioned
    case failed
}

private final class AppleRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard request.url.map(AppleBezels.isAppleHTTPS) == true else {
            completionHandler(nil)
            return
        }
        var redirected = request
        if task.originalRequest?.httpMethod == "HEAD" { redirected.httpMethod = "HEAD" }
        completionHandler(redirected)
    }
}

struct AppleClient: Sendable {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 1_200
        configuration.httpMaximumConnectionsPerHost = 5
        session = URLSession(configuration: configuration, delegate: AppleRedirects(), delegateQueue: nil)
    }

    func catalog() async throws -> CatalogScan {
        var request = URLRequest(url: AppleBezels.page, timeoutInterval: 25)
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (html, response) = try await session.data(for: request)
        _ = try validate(response)
        let products: [BezelProduct]
        do { products = try CatalogParser.parse(html) }
        catch { throw BezelError.invalidCatalog }

        let urls = Set(products.flatMap { $0.assets.map(\.url) })
        let scan = await probeRevisions(for: urls)
        try Task.checkCancellation()
        let enriched = products.map { product in
            BezelProduct(name: product.name, assets: product.assets.map { BezelAsset(url: $0.url, revision: scan.revisions[$0.url]) })
        }
        return CatalogScan(products: enriched, failedURLs: scan.failedURLs, unversionedURLs: scan.unversionedURLs)
    }

    func probeRevisions(for urls: Set<URL>) async -> RevisionScan {
        await withTaskGroup(of: (URL, RevisionProbe).self) { group in
            var pending = urls.makeIterator()
            for _ in 0..<5 {
                guard let url = pending.next() else { break }
                group.addTask { (url, await revision(for: url)) }
            }
            var revisions: [URL: AssetRevision] = [:]
            var failedURLs: Set<URL> = []
            var unversionedURLs: Set<URL> = []
            for await (url, probe) in group {
                switch probe {
                case .versioned(let revision): revisions[url] = revision
                case .failed: failedURLs.insert(url)
                case .unversioned: unversionedURLs.insert(url)
                }
                if let nextURL = pending.next() { group.addTask { (nextURL, await self.revision(for: nextURL)) } }
            }
            return RevisionScan(revisions: revisions, failedURLs: failedURLs, unversionedURLs: unversionedURLs)
        }
    }

    func download(_ asset: BezelAsset) async throws -> URL {
        guard AppleBezels.isAppleHTTPS(asset.url), AppleBezels.formats.contains(asset.url.pathExtension.lowercased()) else {
            throw BezelError.unexpectedDownload
        }
        var request = URLRequest(url: asset.url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (localFile, response) = try await session.download(for: request)
        do {
            let http = try validate(response)
            guard http.mimeType != "text/html" else { throw BezelError.unexpectedDownload }
            return localFile
        } catch {
            try? FileManager.default.removeItem(at: localFile)
            throw error
        }
    }

    private func revision(for url: URL) async -> RevisionProbe {
        guard !Task.isCancelled, AppleBezels.isAppleHTTPS(url) else { return .failed }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, let finalURL = http.url, AppleBezels.isAppleHTTPS(finalURL) else { return .failed }
        if http.statusCode == 405 || http.statusCode == 501 { return .unversioned }
        guard http.statusCode == 200, http.mimeType != "text/html", http.mimeType != "application/xhtml+xml" else { return .failed }
        guard let revision = AssetRevision(http) else { return .unversioned }
        return .versioned(revision)
    }

    private func validate(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url, AppleBezels.isAppleHTTPS(url) else {
            throw BezelError.unexpectedDownload
        }
        // Catalog scans and downloads request complete representations. A partial
        // page can still parse successfully and incorrectly mark products as removed.
        guard http.statusCode == 200 else { throw BezelError.http(http.statusCode) }
        return http
    }
}
