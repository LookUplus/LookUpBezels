import Foundation
import ImageIO

@main
struct RegressionChecks {
    static func main() async throws {
        try checkCatalogReconciliation()
        let baseline = try CatalogParser.parse(Data(catalog.utf8))
        try require(baseline.map(\.name) == ["iPhone Example", "Apple Watch Series 11"], "Read only Photoshop cards in the bezel section")
        try require(baseline[0].assets.count == 2, "Keep multiple Photoshop packages in a single product")
        try require(baseline[1].assets[0].url.pathExtension == "zip", "Accept Apple-relative asset URLs")
        let foreign = catalog.replacingOccurrences(of: "devimages-cdn.apple.com", with: "third-party.invalid")
        let broken = catalog.replacingOccurrences(of: "id=\"product-bezels\"", with: "id=\"changed\"")
            .replacingOccurrences(of: "Product Bezels", with: "Different section")
        try require((try? CatalogParser.parse(Data(foreign.utf8))) == nil, "Reject the whole scan if a Photoshop source is unexpected")
        try require((try? CatalogParser.parse(Data(broken.utf8))) == nil, "Treat a missing section as a failed check")

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var state = WatchState()
        state.recordCatalog(baseline, at: date)
        try require(state.jobs.isEmpty && state.events.isEmpty, "First check creates a quiet baseline")

        var watch = baseline[1]
        watch.assets[0].revision = AssetRevision(tag: "old", modified: nil, bytes: 200)
        let phone = baseline[0]
        state.recordCatalog([phone, watch], at: date)
        watch.assets[0].revision = AssetRevision(tag: "new", modified: nil, bytes: 200)
        var added = watch
        added.name = "MacBook Example"
        added.assets[0] = BezelAsset(url: URL(string: "https://devimages-cdn.apple.com/example.dmg")!)
        state.recordCatalog([watch, added], at: date)
        try require(state.jobs.map(\.kind) == [.updated, .added], "Same URL with changed ETag and a new product both queue downloads")
        try require(state.suspectedRemovals == [phone.id] && state.events.isEmpty, "One absent check does not announce delisting")

        let receipt = DownloadReceipt(directoryName: "Watch", fileCount: 2)
        let watchJob = state.jobs[0]
        state.finish(watchJob, receipt: receipt, at: date)
        state.recordCatalog([watch, added], at: date)
        try require(state.jobs.map(\.kind) == [.added], "An unchanged version is not downloaded twice")
        try require(state.events.first?.kind == .removed && state.events.first?.download == nil, "Delisting produces a notification without a file")
        try require(state.unsentNotifications.count == 2, "Changes remain queued until notification delivery")

        var withoutHeaders = watch
        withoutHeaders.assets[0].revision = nil
        state.recordCatalog([withoutHeaders, added], at: date)
        state.recordCatalog([watch, added], at: date)
        try require(state.jobs.count == 1, "Temporary CDN metadata failure preserves the prior revision")
        var renamed = watch
        renamed.name = "Apple Watch 11"
        state.recordCatalog([renamed, added], at: date)
        try require(state.jobs.count == 1 && state.suspectedRemovals.isEmpty, "A heading rename with identical assets is not a new product")

        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("BezelChecks-\(UUID().uuidString)")
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let store = StateStore(file: scratch.appendingPathComponent("state.json"))
        try store.save(state)
        let restored = try store.load()
        try require(restored.jobs.first?.id == state.jobs.first?.id && restored.unsentNotifications == state.unsentNotifications,
                    "Restart retains the same download destinations and pending notifications")

        let source = scratch.appendingPathComponent("source")
        let nested = source.appendingPathComponent("Black")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        try checkPSDStructure(in: scratch)
        let psd = PSDFixture.rgb
        try psd.write(to: nested.appendingPathComponent("Example.PsD"))
        try Data("PNG".utf8).write(to: nested.appendingPathComponent("preview.png"))
        try Data("invalid".utf8).write(to: source.appendingPathComponent("Malformed.psd"))
        try files.createSymbolicLink(at: source.appendingPathComponent("Alias.psd"), withDestinationURL: nested.appendingPathComponent("Example.PsD"))

        let archive = scratch.appendingPathComponent("source.zip")
        try runTar(arguments: ["-acf", archive.path, "-C", source.path, "."])
        let output = scratch.appendingPathComponent("output")
        let count = try PSDArchive.extract(archive, fileName: archive.lastPathComponent, into: output, scratch: scratch)
        try require(count == 1 && files.fileExists(atPath: output.appendingPathComponent("Black/Example.PsD").path),
                    "Keep PSD variants and skip previews, symlinks, or invalid PSD content")
        try require(!files.fileExists(atPath: output.appendingPathComponent("Black/preview.png").path), "Only publish PSD files")

        let licensed = try fixtureImage(in: scratch, file: "with-license.dmg", text: "Sample terms for the regression check.")
        let revised = try fixtureImage(in: scratch, file: "revised.dmg", text: "Revised sample terms for the regression check.")
        let noLicense = try fixtureImage(in: scratch, file: "without-license.dmg", text: nil)
        let license = try AppleLicense.read(from: licensed)
        let changed = try AppleLicense.read(from: revised)
        let absent = try AppleLicense.read(from: noLicense)
        try require(license?.text == "Sample terms for the regression check.", "Show the embedded original text")
        try require(license?.id != changed?.id && absent == nil, "Distinguish revised terms from an image without a license")
        do {
            _ = try PSDArchive.extract(licensed, fileName: licensed.lastPathComponent, into: output, scratch: scratch)
            try require(false, "A disk image with unseen terms must await confirmation before mounting")
        } catch BezelError.licenseRequired(let pending) {
            try require(pending == license, "Queue the terms shown by that specific resource package")
        }

        try await checkPendingImages(in: scratch)

        if CommandLine.arguments.count > 1 {
            let sample = URL(fileURLWithPath: CommandLine.arguments[1])
            let real = try AppleLicense.read(from: sample)
            try require(real?.text.localizedCaseInsensitiveContains("APP STORE MARKETING ARTWORK LICENSE") == true,
                        "Read the actual Apple product bezel terms")
            print("Recognized Apple’s terms in the official disk image.")
        }
        print("Passed catalog parsing, version updates, removal confirmation, restart persistence, PSD extraction and consent gating.")
    }

    private static func checkCatalogReconciliation() throws {
        let iconLink = catalog.replacingOccurrences(of: ".dmg\"><b>Photoshop, PNG</b>", with: ".dmg\" aria-label=\"Photoshop\"><span></span>")
        let baseline = try CatalogParser.parse(Data(iconLink.utf8))
        try require(baseline[0].assets.count == 2, "Recognize Photoshop links described only by their accessibility label")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var product = baseline[0]
        product.assets[0].revision = AssetRevision(tag: "v1", modified: nil, bytes: 100)
        var state = WatchState()
        state.recordCatalog([product], at: date)
        product.assets[0].revision = AssetRevision(tag: nil, modified: nil, bytes: 200)
        state.recordCatalog([product], at: date)
        try require(state.jobs.count == 1, "A size change is enough to detect a replacement")
        let job = state.jobs[0]
        let receipt = DownloadReceipt(directoryName: "example", fileCount: 2)
        state.finish(job, receipt: receipt, at: date)
        state.finish(job, receipt: receipt, at: date)
        try require(state.events.count == 1, "Repeated completion does not duplicate history")
        product.assets[0].revision = AssetRevision(tag: "v2", modified: nil, bytes: 200)
        product.assets.reverse()
        state.recordCatalog([product], at: date)
        try require(state.jobs.isEmpty, "Restored ETag and reordered links do not repeat the update")
        product.assets.removeLast()
        state.recordCatalog([product], at: date)
        try require(state.jobs.map(\.kind) == [.updated], "Removing one package updates the surviving product")

        var legacy = WatchState()
        var duplicated = product
        duplicated.assets.append(product.assets[0])
        legacy.recordCatalog([duplicated, duplicated], at: date)
        legacy.recordCatalog([product], at: date)
        try require(legacy.products == [product] && legacy.jobs.isEmpty, "Repeated keys in previous state reconcile safely")
    }

    private static func fixtureImage(in scratch: URL, file: String, text: String?) throws -> URL {
        var resources: [String: Any] = [:]
        if let text {
            resources = ["LPic": [], "TEXT": [["ID": "5000", "Name": "English", "Data": Data(text.utf8)]]]
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["resource-fork": resources], format: .xml, options: 0)
        var footer = Data(repeating: 0, count: 512)
        footer.replaceSubrange(0..<4, with: Data("koly".utf8))
        var length = UInt64(plist.count).bigEndian
        withUnsafeBytes(of: &length) { footer.replaceSubrange(224..<232, with: $0) }
        let path = scratch.appendingPathComponent(file)
        try (plist + footer).write(to: path)
        return path
    }

    private static func checkPSDStructure(in scratch: URL) throws {
        let rgb = PSDFixture.rgb
        let decoded = CGImageSourceCreateWithData(rgb as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try require(decoded?.width == 1 && decoded?.height == 1, "Verify the PSD fixture independently with ImageIO")

        func accepted(_ bytes: Data, name: String) throws -> Bool {
            let file = scratch.appendingPathComponent(name).appendingPathExtension("psd")
            try bytes.write(to: file)
            do {
                return try PSDArchive.extract(file, fileName: file.lastPathComponent, into: scratch.appendingPathComponent("validated"),
                                              scratch: scratch) == 1
            } catch BezelError.unexpectedDownload { return false }
        }

        let sections = rgb.prefix(38)
        let rle = sections + Data([0, 1, 0, 2, 0, 2, 0, 2, 0, 255, 0, 0, 0, 0])
        let zipped = sections + Data([0, 2, 120, 156, 251, 207, 192, 0, 0, 3, 0, 1, 0])
        let layeredWithPreview = PSDFixture.layered + rgb.suffix(from: 38)
        for (name, data) in [("raw", rgb), ("rle", rle), ("zipped", zipped), ("layers", PSDFixture.layered),
                             ("tagged-layers", PSDFixture.taggedLayers), ("layers-and-preview", layeredWithPreview)] {
            try require(try accepted(data, name: name), "Preserve a valid \(name) PSD")
        }

        func changing(_ index: Int, to value: UInt8) -> Data {
            var result = rgb
            result[index] = value
            return result
        }
        let invalid: [(String, Data)] = [
            ("header-only", rgb.prefix(26)), ("zero-width", changing(21, to: 0)),
            ("too-many-channels", changing(13, to: 57)), ("unknown-depth", changing(23, to: 3)),
            ("resource-past-end", changing(30, to: 255)), ("missing-pixel", rgb.dropLast()),
            ("truncated-rows", rle.dropLast()), ("truncated-zlib-header", zipped.prefix(41)),
            ("truncated-layer-section", PSDFixture.layered.dropLast())
        ]
        for (name, data) in invalid {
            try require(try !accepted(data, name: name), "Reject \(name) before publishing a PSD")
        }
    }

    private static func runTar(arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        task.arguments = arguments
        try task.run()
        task.waitUntilExit()
        try require(task.terminationStatus == 0, "Create a test archive")
    }

    private static func require(_ result: Bool, _ message: String) throws {
        if !result { throw NSError(domain: "RegressionChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func checkPendingImages(in scratch: URL) async throws {
        let files = FileManager.default
        let directory = scratch.appendingPathComponent("pending", isDirectory: true)
        let cache = PendingImageCache(directory: directory)
        let source = URL(string: "https://developer.apple.com/fixtures/sample.dmg")!
        let asset = BezelAsset(url: source, revision: AssetRevision(tag: "v1", modified: nil, bytes: nil))
        let product = BezelProduct(name: "Example", assets: [asset])
        let job = DownloadJob(product: product, kind: .manual, detectedAt: Date.now)
        let location = DownloadLocation(root: scratch.appendingPathComponent("published"))
        let restored = scratch.appendingPathComponent("restored.dmg")
        let old = try fixtureImage(in: scratch, file: "old.dmg", text: "Prior terms")
        let current = try fixtureImage(in: scratch, file: "new.dmg", text: "New terms")
        let oldLicense = try AppleLicense.read(from: old)!
        let newLicense = try AppleLicense.read(from: current)!
        cache.save(old, jobID: job.id, asset: asset)
        cache.save(current, jobID: job.id, asset: asset)
        var updated = asset
        updated.revision = AssetRevision(tag: "v2", modified: nil, bytes: nil)
        try require(!cache.restore(jobID: job.id, asset: updated, to: restored)
                    && !cache.restore(jobID: UUID(), asset: asset, to: restored), "Isolate cached downloads by job and revision")

        let installer = PSDInstaller(apple: AppleClient(), location: location, pendingImages: cache)
        do {
            _ = try await installer.install(job, approvedLicenses: [oldLicense.id])
            try require(false, "Recheck the terms in a cached image before mounting")
        } catch BezelError.licenseRequired(let pending) {
            try require(pending == newLicense, "Present the current terms and reuse the pending image without another download")
        }
        try require(!files.fileExists(atPath: location.folder(for: job).path), "Never publish a partially approved download")
        let saved = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        try require(saved.count == 1, "A cache collision retains only the current package")
        try files.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: saved[0].path)
        try require(!cache.restore(jobID: job.id, asset: asset, to: restored), "Expired packages trigger a fresh download")
        cache.prune()
        try require(!files.fileExists(atPath: saved[0].path), "Release space occupied by expired packages")

        let destination = location.folder(for: job)
        try files.createSymbolicLink(at: destination, withDestinationURL: scratch.appendingPathComponent("source"))
        do {
            _ = try await installer.install(job, approvedLicenses: [])
            try require(false, "Never follow an unrelated folder in place of the download")
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let original = try destination.resourceValues(forKeys: [.isSymbolicLinkKey])
            try require(original.isSymbolicLink == true, "Preserve the conflicting item so the user can move it")
        }

        var longJob = job
        longJob.product.name = String(repeating: "🖥️", count: 120)
        try require(location.folder(for: longJob).lastPathComponent.utf8.count <= 255, "Keep Unicode download names within filesystem limits")
    }

    private static let catalog = """
    <!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
    <section><div class="grid-item"><h5>Unrelated Photoshop</h5><a href="/example.psd">Photoshop</a></div></section>
    <section class="section" id="product-bezels"><h2>Product Bezels</h2><div class="grid">
        <div class="grid-item large-span-4"><h5>iPhone Example</h5><div><a href="https://devimages-cdn.apple.com/Bezel-iPhone.dmg"><b>Photoshop, PNG</b></a></div></div>
        <div class="grid-item"><h5>iPhone Example</h5><a href="https://devimages-cdn.apple.com/Alternate.psd">PSD</a></div>
        <div class="grid-item"><h5>Apple Watch Series&nbsp;11</h5><a href="/design/resources/download/watch.zip">Photoshop, PNG</a></div>
        <div class="grid-item"><h5>Live Video</h5><a href="/example.zip">Keynote</a></div>
    </div></section></body></html>
    """
}
