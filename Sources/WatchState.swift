import Foundation

enum ChangeKind: String, Codable, Sendable {
    case added, updated, removed, manual

    var label: String {
        switch self {
        case .added: "新增"
        case .updated: "更新"
        case .removed: "下架"
        case .manual: "手动下载"
        }
    }

    var icon: String {
        switch self {
        case .added: "plus"
        case .updated: "arrow.clockwise"
        case .removed: "minus"
        case .manual: "arrow.down"
        }
    }
}

struct DownloadJob: Identifiable, Codable, Sendable {
    var id = UUID()
    var product: BezelProduct
    let kind: ChangeKind
    let detectedAt: Date
    var failures = 0
    var retryAt: Date?
    var problem: String?
    var license: AppleLicense?

    mutating func retry(after error: Error, at date: Date) {
        let delays: [TimeInterval] = [5, 15, 30, 60, 120, 360]
        retryAt = date.addingTimeInterval(60 * delays[min(failures, delays.count - 1)])
        failures += 1
        problem = error.localizedDescription
    }
}

struct DownloadReceipt: Codable, Sendable {
    let directoryName: String
    let fileCount: Int
}

struct BezelEvent: Identifiable, Codable, Sendable {
    var id = UUID()
    let kind: ChangeKind
    let productName: String
    let date: Date
    var download: DownloadReceipt?
}

struct RevisionGaps: Codable, Sendable {
    let failedURLs: Set<URL>
    let unversionedURLs: Set<URL>
    let retryAt: Date?
    private let attempts: Int

    init?(failed: Set<URL>, unversioned: Set<URL>, at date: Date, previous: RevisionGaps? = nil) {
        guard !failed.isEmpty || !unversioned.isEmpty else { return nil }
        failedURLs = failed
        unversionedURLs = unversioned
        let minutes = [10, 30, 60, 180, 360]
        attempts = previous.map { min(max(0, $0.attempts), minutes.count - 2) + 1 } ?? 0
        retryAt = failed.isEmpty ? nil : date.addingTimeInterval(TimeInterval(minutes[attempts] * 60))
    }
}

struct WatchState: Codable, Sendable {
    var products: [BezelProduct] = []
    var lastCatalogCheck: Date?
    var revisionGaps: RevisionGaps?
    var suspectedRemovals: Set<String> = []
    var jobs: [DownloadJob] = []
    var events: [BezelEvent] = []
    var unsentNotifications: Set<UUID> = []

    mutating func recordCatalog(_ scan: CatalogScan, at date: Date) {
        recordCatalog(scan.products, at: date)
        revisionGaps = RevisionGaps(failed: scan.failedURLs, unversioned: scan.unversionedURLs, at: date)
    }

    mutating func recordCatalog(_ observed: [BezelProduct], at date: Date) {
        defer { lastCatalogCheck = date }
        guard lastCatalogCheck != nil else {
            products = observed
            return
        }

        let previousByID = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentIDs = Set(observed.map(\.id))
        var matched: Set<String> = []
        var next: [BezelProduct] = []

        for var product in observed {
            // Apple can adjust a heading while keeping the same resource package.
            let prior = previousByID[product.id] ?? products.first {
                !currentIDs.contains($0.id) && !matched.contains($0.id) && $0.urls == product.urls
            }

            if let prior {
                matched.insert(prior.id)
                reconcile(&product, with: prior, at: date)
            } else {
                enqueue(product, kind: .added, at: date)
            }
            next.append(product)
        }

        var missing: Set<String> = []
        for prior in products where !matched.contains(prior.id) {
            if suspectedRemovals.contains(prior.id) {
                jobs.removeAll { $0.product.id == prior.id }
                recordEvent(BezelEvent(kind: .removed, productName: prior.name, date: date))
            } else {
                missing.insert(prior.id)
                next.append(prior)
            }
        }
        suspectedRemovals = missing
        products = next
    }

    // A metadata-only retry is not a second observation of the product listing.
    mutating func recordRevisions(_ scan: RevisionScan, at date: Date) {
        guard let gaps = revisionGaps else { return }
        for index in products.indices {
            let previous = products[index]
            guard !suspectedRemovals.contains(previous.id),
                  !previous.urls.isDisjoint(with: scan.revisions.keys) else { continue }
            var product = previous
            for asset in product.assets.indices {
                if let revision = scan.revisions[product.assets[asset].url] {
                    product.assets[asset].revision = revision
                }
            }
            reconcile(&product, with: previous, at: date)
            products[index] = product
        }
        revisionGaps = RevisionGaps(failed: scan.failedURLs,
                                    unversioned: gaps.unversionedURLs.union(scan.unversionedURLs),
                                    at: date, previous: gaps)
    }

    private mutating func reconcile(_ product: inout BezelProduct, with prior: BezelProduct, at date: Date) {
        let oldAssets = Dictionary(prior.assets.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var hasUpdate = product.urls != prior.urls
        for index in product.assets.indices {
            let asset = product.assets[index]
            guard let previous = oldAssets[asset.url]?.revision else { continue }
            if let current = asset.revision, current.differs(from: previous) {
                // After a confirmed change, missing validators belong to the previous file.
                hasUpdate = true
            } else {
                product.assets[index].revision = asset.revision?.fillingMissingFields(from: previous) ?? previous
            }
        }

        if hasUpdate {
            let kind: ChangeKind = jobs.contains { $0.product.id == prior.id && $0.kind == .added } ? .added : .updated
            jobs.removeAll { $0.product.id == prior.id }
            enqueue(product, kind: kind, at: date)
        } else {
            for index in jobs.indices where jobs[index].product.id == prior.id {
                jobs[index].product = product
            }
        }
    }

    mutating func enqueue(_ product: BezelProduct, kind: ChangeKind, at date: Date) {
        guard !jobs.contains(where: { $0.product.id == product.id }) else { return }
        jobs.append(DownloadJob(product: product, kind: kind, detectedAt: date))
    }

    mutating func finish(_ job: DownloadJob, receipt: DownloadReceipt, at date: Date) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs.remove(at: index)
        recordEvent(BezelEvent(id: job.id, kind: job.kind, productName: job.product.name, date: date, download: receipt))
    }

    private mutating func recordEvent(_ event: BezelEvent) {
        events.insert(event, at: 0)
        if event.kind != .manual { unsentNotifications.insert(event.id) }
        if events.count > 200 {
            events.removeLast(events.count - 200)
            unsentNotifications.formIntersection(events.map(\.id))
        }
    }
}

struct StateStore {
    let file: URL

    static var standard: Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(file: support.appendingPathComponent("LookUp Bezels", isDirectory: true).appendingPathComponent("state.json"))
    }

    func load() throws -> WatchState {
        do {
            return try JSONDecoder().decode(WatchState.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return WatchState()
        } catch {
            throw BezelError.storage(error.localizedDescription)
        }
    }

    func save(_ state: WatchState) throws {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file, options: [.atomic])
        } catch {
            throw BezelError.storage(error.localizedDescription)
        }
    }
}
