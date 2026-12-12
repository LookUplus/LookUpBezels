import Foundation

private final class RevisionProtocol: URLProtocol, @unchecked Sendable {
    static let names = ["tagged", "unavailable", "limited", "offline", "noheaders", "nohead"]

    static func url(_ name: String) -> URL {
        AppleBezels.page.appendingPathComponent(name + ".psd")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 200
        var headers = [String: String]()
        var body = Data()
        if url == AppleBezels.page && request.httpMethod == "GET" {
            let cards = Self.names.map { name in
                "<div class='grid-item'><h5>\(name)</h5><a href='\(Self.url(name).absoluteString)'>Photoshop</a></div>"
            }.joined()
            body = Data("<html><body><section id='product-bezels'>\(cards)</section></body></html>".utf8)
            headers["Content-Type"] = "text/html"
        } else if request.httpMethod == "HEAD" {
            switch url.lastPathComponent {
            case "tagged.psd": headers["ETag"] = "v1"
            case "unavailable.psd": status = 503
            case "limited.psd": status = 429
            case "nohead.psd": status = 405
            case "noheaders.psd": break
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
@MainActor
private struct RevisionChecks {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RevisionProtocol.self]
        let apple = AppleClient(configuration: config)
        let scan = try await apple.catalog()
        let failed = Set(["offline", "limited", "unavailable"].map(RevisionProtocol.url))
        let unversioned = Set(["noheaders", "nohead"].map(RevisionProtocol.url))
        try require(scan.failedURLs == failed && scan.unversionedURLs == unversioned, "Classify transient HEAD failures and unavailable validators separately")
        try require(scan.products.count == 6 && scan.products.first?.assets.first?.revision?.tag == "v1",
                    "Keep all catalog products and attach successful revisions")

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("BezelRevisions-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = StateStore(file: scratch.appendingPathComponent("state.json"))
        let suite = "LookUpBezels.RevisionChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "automaticChecks")
        defaults.set(24, forKey: "intervalHours")
        let runtime = MonitorRuntime(store: store, location: DownloadLocation(root: scratch.appendingPathComponent("downloads")),
                                     apple: apple, defaults: defaults,
                                     pendingImages: PendingImageCache(directory: scratch.appendingPathComponent("images")))
        runtime.checkNow()
        let timeout = ContinuousClock.now + .seconds(10)
        while runtime.isWorking {
            try require(ContinuousClock.now < timeout, "Manual catalog check timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(runtime.catalogProblem == nil && runtime.state.revisionGaps?.failedURLs == failed &&
                    runtime.state.revisionGaps?.unversionedURLs == unversioned && runtime.scheduledCheck == nil,
                    "A paused manual check should preserve products and partial coverage")
        runtime.setAutomatic(true)
        let delay = runtime.scheduledCheck?.timeIntervalSinceNow ?? 0
        runtime.setAutomatic(false)
        try require((590...601).contains(delay), "An initial metadata retry should precede the 24-hour catalog check")
        let reopened = try store.load()
        try require(reopened.revisionGaps?.failedURLs == failed && reopened.revisionGaps?.retryAt == runtime.state.revisionGaps?.retryAt,
                    "Failed URLs and retry deadlines should survive relaunch")
        try verifyRetryAndRecovery(scan, store: store)
        print("Passed HTTP revision classification, partial checks, retry scheduling, persisted backoff and targeted recovery.")
    }

    private static func verifyRetryAndRecovery(_ scan: CatalogScan, store: StateStore) throws {
        let old = AssetRevision(tag: "old", modified: nil, bytes: nil)
        let new = AssetRevision(tag: "new", modified: nil, bytes: nil)
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        var baseline = scan.products
        let changed = RevisionProtocol.url("unavailable")
        let index = baseline.firstIndex { $0.urls.contains(changed) }!
        baseline[index].assets[0].revision = old
        let missing = BezelProduct(name: "Previously listed", assets: [BezelAsset(url: RevisionProtocol.url("missing"))])
        baseline.append(missing)
        var state = WatchState()
        state.recordCatalog(baseline, at: earlier)
        state.recordCatalog(scan, at: earlier)
        try require(state.revisionGaps?.retryAt == earlier.addingTimeInterval(600), "First retry should be ten minutes away")
        let repeatFailure = RevisionScan(revisions: [:], failedURLs: scan.failedURLs, unversionedURLs: [])
        let retry = earlier.addingTimeInterval(600)
        try store.save(state)
        state = try store.load()
        state.recordRevisions(repeatFailure, at: retry)
        let next = retry.addingTimeInterval(1_800)
        try require(state.revisionGaps?.retryAt == next && state.revisionGaps?.failedURLs == scan.failedURLs,
                    "Repeated failures should reschedule in thirty minutes")
        let recovered = Dictionary(uniqueKeysWithValues: scan.failedURLs.map { ($0, new) })
        state.recordRevisions(RevisionScan(revisions: recovered, failedURLs: [], unversionedURLs: []), at: next)
        try require(state.jobs.map(\.product.id) == [baseline[index].id] && state.jobs.first?.kind == .updated,
                    "Only a recovered URL with a previously observed version change should queue an update")
        try require(state.products[index].assets.first?.revision == new && state.products.first?.assets.first?.revision?.tag == "v1",
                    "A targeted retry should preserve known revisions on unrelated products")
        try require(state.lastCatalogCheck == earlier && state.suspectedRemovals == [missing.id] &&
                    !state.events.contains(where: { $0.kind == .removed }),
                    "Metadata retries must not confirm a product removal or count as a new listing")
        try require(state.revisionGaps?.retryAt == nil && state.revisionGaps?.unversionedURLs == scan.unversionedURLs,
                    "A completed retry should preserve unsupported URLs without scheduling more work")
        let complete = state.products.map { product in
            BezelProduct(name: product.name, assets: product.assets.map { BezelAsset(url: $0.url, revision: $0.revision ?? new) })
        }
        state.recordCatalog(CatalogScan(products: complete, failedURLs: [], unversionedURLs: []), at: next)
        try require(state.revisionGaps == nil, "A fully covered catalog should clear the old coverage warning")
    }

    private static func require(_ verified: Bool, _ message: String) throws {
        if !verified { throw NSError(domain: "RevisionChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
