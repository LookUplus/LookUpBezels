import Foundation

// Run separately from RegressionChecks; exercise the real scheduler and download path offline.
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let firstRequest = DispatchSemaphore(value: 0)
    static let finishFirst = DispatchSemaphore(value: 0)
    static let photoshopFile = Data([0x38, 0x42, 0x50, 0x53, 0, 1] + Array(repeating: 0, count: 20))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "developer.apple.com", url.pathExtension == "psd" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        if url.lastPathComponent == "first.psd" {
            Self.firstRequest.signal()
            guard Self.finishFirst.wait(timeout: .now() + 10) == .success else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
        }

        let status = url.lastPathComponent == "unavailable.psd" ? 503 : 200
        let body = status == 200 ? Self.photoshopFile : Data()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/octet-stream",
                                                      "Content-Length": String(body.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
@MainActor
private struct RuntimeChecks {
    static func main() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("BezelRuntime-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let suite = "LookUpBezels.RuntimeChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "automaticChecks")
        let store = StateStore(file: scratch.appendingPathComponent("state.json"))
        let location = DownloadLocation(root: scratch.appendingPathComponent("output"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]

        let first = product("first"), second = product("second"), deferred = product("deferred")
        let unavailable = product("unavailable")
        let date = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        var seed = WatchState()
        seed.recordCatalog([first, second, deferred, unavailable], at: date)
        var parked = DownloadJob(product: deferred, kind: .manual, detectedAt: date)
        parked.retry(after: URLError(.timedOut), at: date)
        seed.jobs = [parked]
        try store.save(seed)

        func runtime() -> MonitorRuntime {
            MonitorRuntime(store: store, location: location, apple: AppleClient(configuration: configuration),
                           defaults: defaults, pendingImages: PendingImageCache(directory: scratch.appendingPathComponent("images")))
        }
        let monitor = runtime()
        try require(!monitor.automatic && monitor.scheduledCheck == nil, "Automatic checks should start paused")
        monitor.download(first)
        try await waitUntil("first download to start") { FixtureProtocol.firstRequest.wait(timeout: .now()) == .success }
        do {
            defer { FixtureProtocol.finishFirst.signal() }
            monitor.download(second)
            monitor.download(second)
            let inFlight = try store.load()
            try require(inFlight.jobs.filter { $0.product.id == second.id }.count == 1,
                        "An item queued during an active download should be persisted exactly once")
        }
        try await waitUntil("manual queue to drain") { !monitor.isWorking }

        let saved = try store.load()
        try require(saved.events.map(\.productName) == [second.name, first.name], "The two manual requests should finish in order")
        try require(saved.jobs.count == 1 && saved.jobs[0].id == parked.id &&
                    saved.jobs[0].retryAt == parked.retryAt && saved.jobs[0].failures == parked.failures,
                    "Requesting another product should preserve a deferred job and its retry time")
        for event in saved.events {
            guard event.kind == .manual, let receipt = event.download, receipt.fileCount == 1 else {
                throw failure("Missing manual download receipt")
            }
            let file = location.root.appendingPathComponent(receipt.directoryName).appendingPathComponent(event.productName + ".psd")
            let data = try Data(contentsOf: file)
            try require(data == FixtureProtocol.photoshopFile, "The receipt should point to the saved PSD")
        }

        monitor.download(unavailable)
        try await waitUntil("failed download to back off") { !monitor.isWorking }
        let failed = try store.load().jobs.first { $0.product.id == unavailable.id }
        try require(failed?.failures == 1 && (failed?.retryAt ?? .distantPast) > Date.now.addingTimeInterval(280),
                    "The initial HTTP failure should be persisted with its five-minute backoff")
        monitor.setInterval(.threeHours)
        monitor.setAutomatic(true)
        try require(monitor.scheduledCheck == date.addingTimeInterval(10_800), "Scheduling should use the last successful catalog check")
        monitor.setAutomatic(false)
        try require(monitor.scheduledCheck == nil && !defaults.bool(forKey: "automaticChecks"), "Pausing should persist and clear the schedule")
        // Restore a version 1.0 queue waiting for license approval, then approve it while a manual run is active.
        let licensed = product("licensed")
        let license = AppleLicense(id: "fixture-terms", text: "Example resource terms")
        var awaiting = DownloadJob(product: licensed, kind: .manual, detectedAt: date)
        awaiting.license = license
        var restartState = try store.load()
        restartState.jobs.append(awaiting)
        try store.save(restartState)
        let restarted = runtime()
        restarted.download(product("another"))
        try require(restarted.isWorking && restarted.needsReview(awaiting), "A restored license should wait for explicit approval")
        restarted.approveLicense(license)
        try await waitUntil("approved download to finish") { !restarted.isWorking }
        let approved = try store.load()
        try require(approved.events.prefix(2).map(\.productName).sorted() == ["another", "licensed"] &&
                    approved.jobs.map(\.failures) == restartState.jobs.dropLast().map(\.failures),
                    "Approval during a run should resume the licensed item and preserve unrelated backoff")
        try require(runtime().approvedLicenses.contains(license.id), "License consent should survive restart")
        print("Passed paused downloads, serial queueing, duplicate requests, saved receipts, retry backoff, scheduling and license approval.")
    }

    private static func product(_ name: String) -> BezelProduct {
        BezelProduct(name: name, assets: [BezelAsset(url: URL(string: "https://developer.apple.com/test/\(name).psd")!)])
    }

    private static func waitUntil(_ description: String, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw failure("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func require(_ result: Bool, _ description: String) throws {
        guard result else { throw failure(description) }
    }

    private static func failure(_ description: String) -> NSError {
        NSError(domain: "RuntimeChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}
