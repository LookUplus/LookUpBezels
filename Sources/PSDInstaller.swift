import CryptoKit
import Foundation

struct DownloadLocation: Sendable {
    let root: URL

    static var standard: Self {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return Self(root: downloads.appendingPathComponent("Apple Product Bezels", isDirectory: true))
    }

    func folder(for job: DownloadJob) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        let safeName = job.product.name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
            .filter { !$0.isEmpty }.joined(separator: "-")
        var title = ""
        for character in safeName.prefix(85) {
            guard title.utf8.count + String(character).utf8.count <= 220 else { break }
            title.append(character)
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let date = formatter.string(from: job.detectedAt)
        let suffix = job.id.uuidString.prefix(8).lowercased()
        return root.appendingPathComponent("\(title) - \(date) - \(suffix)", isDirectory: true)
    }
}

// Keep only images waiting for consent. The normal download path also works if the cache is purged.
struct PendingImageCache: Sendable {
    let directory: URL
    private let lifetime: TimeInterval = 48 * 3_600
    private let byteLimit = 2 * 1_024 * 1_024 * 1_024

    static var standard: Self {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return Self(directory: caches.appendingPathComponent("com.lookuplus.bezels/PendingImages", isDirectory: true))
    }

    private func imageURL(jobID: UUID, asset: BezelAsset) -> URL {
        let identity = [asset.url.absoluteString, asset.revision?.tag ?? "", asset.revision?.modified ?? "",
                        asset.revision?.bytes.map(String.init) ?? ""].joined(separator: "\u{0}")
        let digest = SHA256.hash(data: Data(identity.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(jobID.uuidString)-\(key).dmg")
    }

    func restore(jobID: UUID, asset: BezelAsset, to target: URL) -> Bool {
        let image = imageURL(jobID: jobID, asset: asset)
        guard let info = try? image.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let date = info.contentModificationDate, date >= Date.now.addingTimeInterval(-lifetime) else { return false }
        do {
            try FileManager.default.moveItem(at: image, to: target)
            return true
        } catch { return false }
    }

    func save(_ archive: URL, jobID: UUID, asset: BezelAsset) {
        let files = FileManager.default
        do {
            let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= byteLimit else { return }
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            prune(reserving: size)
            try files.setAttributes([.modificationDate: Date.now], ofItemAtPath: archive.path)
            let target = imageURL(jobID: jobID, asset: asset)
            if files.fileExists(atPath: target.path) {
                _ = try files.replaceItemAt(target, withItemAt: archive, options: .usingNewMetadataOnly)
            } else {
                try files.moveItem(at: archive, to: target)
            }
        } catch {
            // A full or unwritable cache must never prevent the license prompt.
        }
    }

    func prune(reserving bytes: Int = 0) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let contents = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let oldest = Date.now.addingTimeInterval(-lifetime)
        let images = contents.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard url.pathExtension == "dmg", let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, let date = values.contentModificationDate else { return nil }
            return (url, size, date)
        }.sorted { $0.date > $1.date }
        var remaining = byteLimit - bytes
        for image in images {
            if image.date < oldest || image.size > remaining {
                try? files.removeItem(at: image.url)
            } else {
                remaining -= image.size
            }
        }
    }
}

struct PSDInstaller: Sendable {
    let apple: AppleClient
    let location: DownloadLocation
    var pendingImages = PendingImageCache.standard

    func install(_ job: DownloadJob, approvedLicenses: Set<String>) async throws -> DownloadReceipt {
        let files = FileManager.default
        let destination = location.folder(for: job)
        if files.fileExists(atPath: destination.path) {
            let info = try destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if info.isDirectory == true, info.isSymbolicLink != true {
                let count = try PSDArchive.files(in: destination).count
                if count > 0 { return DownloadReceipt(directoryName: destination.lastPathComponent, fileCount: count) }
            }
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "下载目录中已有同名项目「\(destination.lastPathComponent)」。请将它移开后重试。"
            ])
        }

        try files.createDirectory(at: location.root, withIntermediateDirectories: true)
        let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: location.root, create: true)
        defer { try? files.removeItem(at: stage) }
        let prepared = stage.appendingPathComponent("PSD", isDirectory: true)
        try files.createDirectory(at: prepared, withIntermediateDirectories: false)
        let scratch = files.temporaryDirectory.appendingPathComponent("LookUp-Bezels-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }

        var count = 0
        pendingImages.prune()
        for (index, asset) in job.product.assets.enumerated() {
            let archive = scratch.appendingPathComponent("package-\(index)").appendingPathExtension(asset.url.pathExtension)
            defer { try? files.removeItem(at: archive) }
            if asset.url.pathExtension.lowercased() != "dmg" || !pendingImages.restore(jobID: job.id, asset: asset, to: archive) {
                let downloaded = try await apple.download(asset)
                defer { try? files.removeItem(at: downloaded) }
                try files.moveItem(at: downloaded, to: archive)
            }
            let output = job.product.assets.count == 1 ? prepared : prepared.appendingPathComponent("资源包 \(index + 1)")
            let name = asset.url.lastPathComponent
            do {
                count += try await Task.detached(priority: .utility) {
                    try PSDArchive.extract(archive, fileName: name, into: output, scratch: scratch, approvedLicenses: approvedLicenses)
                }.value
            } catch BezelError.licenseRequired(let license) {
                pendingImages.save(archive, jobID: job.id, asset: asset)
                throw BezelError.licenseRequired(license)
            }
        }

        guard count > 0 else { throw BezelError.noPhotoshopFiles }
        try files.moveItem(at: prepared, to: destination)
        return DownloadReceipt(directoryName: destination.lastPathComponent, fileCount: count)
    }
}

enum PSDArchive {
    static func extract(_ source: URL, fileName: String, into destination: URL, scratch: URL,
                        approvedLicenses: Set<String> = []) throws -> Int {
        switch source.pathExtension.lowercased() {
        case "psd":
            guard try isPSD(source) else { throw BezelError.unexpectedDownload }
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let name = URL(fileURLWithPath: fileName).lastPathComponent
            try FileManager.default.copyItem(at: source, to: destination.appendingPathComponent(name))
            return 1
        case "zip":
            let expanded = try temporaryDirectory(in: scratch)
            defer { try? FileManager.default.removeItem(at: expanded) }
            let command = try run("/usr/bin/tar", ["-xf", source.path, "-C", expanded.path, "--no-same-owner",
                                                   "--no-same-permissions", "--no-xattrs", "--no-acls",
                                                   "--include", "*.[pP][sS][dD]"])
            guard command.status == 0 else { throw BezelError.zip(command.message) }
            return try collectPSDs(in: expanded, to: destination, move: true)
        case "dmg":
            let license = try AppleLicense.read(from: source)
            if let license, !approvedLicenses.contains(license.id) { throw BezelError.licenseRequired(license) }
            return try withMountedImage(source, in: scratch, consent: license != nil) { mount in
                try collectPSDs(in: mount, to: destination, move: false)
            }
        default:
            throw BezelError.unexpectedDownload
        }
    }

    static func files(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var readError: Error?
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                  errorHandler: { _, error in readError = error; return false }) else {
            throw BezelError.noPhotoshopFiles
        }
        var result: [URL] = []
        for case let file as URL in enumerator {
            let properties = try file.resourceValues(forKeys: keys)
            if properties.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if properties.isRegularFile == true, file.pathExtension.lowercased() == "psd", try isPSD(file) {
                result.append(file)
            }
        }
        if let readError { throw readError }
        return result
    }

    private static func isPSD(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let header = try handle.read(upToCount: 26), header.count == 26,
              header.prefix(6).elementsEqual([0x38, 0x42, 0x50, 0x53, 0, 1]),
              header[6..<12].allSatisfy({ $0 == 0 }) else { return false }
        let channels = bigEndianValue(header[12..<14])
        let height = bigEndianValue(header[14..<18])
        let width = bigEndianValue(header[18..<22])
        let depth = bigEndianValue(header[22..<24])
        let colorMode = bigEndianValue(header[24..<26])
        guard (1...56).contains(channels), (1...30_000).contains(width), (1...30_000).contains(height),
              [1, 8, 16, 32].contains(depth), [0, 1, 2, 3, 4, 7, 8, 9].contains(colorMode) else { return false }

        // The color, image resources and layer/mask sections each start with a 32-bit length.
        var offset: UInt64 = 26
        for section in 0..<3 {
            guard offset <= fileSize, fileSize - offset >= 4,
                  let field = try handle.read(upToCount: 4), field.count == 4 else { return false }
            offset += 4
            let length = bigEndianValue(field)
            guard length <= fileSize - offset else { return false }
            if section == 2, offset + length == fileSize {
                // A layered PSD saved without a merged preview can end at this boundary.
                return try containsLayerRecords(handle, start: offset, length: length)
            }
            offset += length
            try handle.seek(toOffset: offset)
        }

        guard fileSize - offset >= 2, let field = try handle.read(upToCount: 2), field.count == 2 else { return false }
        let available = fileSize - offset - 2
        let rows = channels * height
        switch bigEndianValue(field) {
        case 0:
            let bytesPerRow = (width * depth + 7) / 8
            return available >= rows * bytesPerRow
        case 1:
            // PackBits stores a 16-bit compressed length per row per channel.
            let tableSize = rows * 2
            guard tableSize <= available else { return false }
            var compressedBytes = available - tableSize
            var remaining = tableSize
            while remaining > 0 {
                let chunkSize = Int(min(remaining, 16_384))
                guard let table = try handle.read(upToCount: chunkSize), table.count == chunkSize else { return false }
                for row in stride(from: 0, to: chunkSize, by: 2) {
                    let length = UInt64(table[row]) << 8 | UInt64(table[row + 1])
                    guard length >= 2, length <= compressedBytes else { return false }
                    compressedBytes -= length
                }
                remaining -= UInt64(chunkSize)
            }
            return true
        case 2, 3:
            // Check the zlib framing without inflating potentially gigabytes of image data.
            guard available >= 8, let prefix = try handle.read(upToCount: 2), prefix.count == 2 else { return false }
            return prefix[0] & 0x0F == 8 && prefix[0] >> 4 <= 7 && bigEndianValue(prefix) % 31 == 0
        default:
            return false
        }
    }

    private static func bigEndianValue(_ bytes: Data.SubSequence) -> UInt64 {
        bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func containsLayerRecords(_ handle: FileHandle, start: UInt64, length: UInt64) throws -> Bool {
        guard length >= 6, let field = try handle.read(upToCount: 4), field.count == 4 else { return false }
        let layerInfo = bigEndianValue(field)
        guard layerInfo <= length - 4 else { return false }

        func hasRecords(in bytes: UInt64) throws -> Bool {
            guard bytes >= 2, let count = try handle.read(upToCount: 2), count.count == 2 else { return false }
            let layers = abs(Int(Int16(bitPattern: UInt16(bigEndianValue(count)))))
            // Even a layer with no channel records has 34 fixed bytes before its extra data.
            return layers > 0 && UInt64(layers) <= (bytes - 2) / 34
        }
        if try hasRecords(in: layerInfo) { return true }

        // High-depth documents may store all layers in tagged blocks after the global mask.
        let end = start + length
        var offset = start + 4 + layerInfo
        try handle.seek(toOffset: offset)
        guard end - offset >= 4, let mask = try handle.read(upToCount: 4), mask.count == 4,
              bigEndianValue(mask) <= end - offset - 4 else { return false }
        offset += 4 + bigEndianValue(mask)
        while end - offset >= 12 {
            try handle.seek(toOffset: offset)
            guard let block = try handle.read(upToCount: 12), block.count == 12,
                  ["8BIM", "8B64"].contains(String(decoding: block.prefix(4), as: UTF8.self)) else { return false }
            let size = bigEndianValue(block[8..<12])
            offset += 12
            guard size <= end - offset else { return false }
            let key = String(decoding: block[4..<8], as: UTF8.self)
            if ["Layr", "Lr16", "Lr32"].contains(key), try hasRecords(in: size) { return true }
            // Top-level additional-layer blocks are padded to four bytes.
            let padded = (size + 3) & ~UInt64(3)
            guard padded <= end - offset else { return false }
            offset += padded
        }
        return false
    }

    private static func collectPSDs(in root: URL, to destination: URL, move: Bool) throws -> Int {
        let selected = try files(in: root)
        guard !selected.isEmpty else { throw BezelError.noPhotoshopFiles }
        let manager = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for source in selected {
            let components = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard components.starts(with: base) else { throw BezelError.unexpectedDownload }
            let relative = components.dropFirst(base.count)
            let target = relative.reduce(destination) { $0.appendingPathComponent($1) }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if move {
                try manager.moveItem(at: source, to: target)
            } else {
                try manager.copyItem(at: source, to: target)
            }
        }
        return selected.count
    }

    private static func withMountedImage<T>(_ image: URL, in scratch: URL, consent: Bool, use: (URL) throws -> T) throws -> T {
        let mount = try temporaryDirectory(in: scratch)
        defer { try? FileManager.default.removeItem(at: mount) }

        let attach: CommandResult
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
            attach = try run("/usr/sbin/diskutil", ["image", "attach", "--readOnly", "--nobrowse",
                                                   "--mountPoint", mount.path, image.path], consent: consent)
        } else {
            attach = try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen",
                                                    "-mountpoint", mount.path], consent: consent)
        }
        guard attach.status == 0 else { throw BezelError.diskImage(attach.message) }

        defer {
            let result = try? run("/usr/bin/hdiutil", ["detach", mount.path])
            if result?.status != 0 { _ = try? run("/usr/sbin/diskutil", ["eject", mount.path]) }
        }
        return try use(mount)
    }

    private static func temporaryDirectory(in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private struct CommandResult {
        let status: Int32
        let message: String
    }

    private static func run(_ executable: String, _ arguments: [String], consent: Bool = false) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if consent {
            let input = Pipe()
            try input.fileHandleForWriting.write(contentsOf: Data("Y\n".utf8))
            try input.fileHandleForWriting.close()
            process.standardInput = input
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        var tail = Data()
        let reader = pipe.fileHandleForReading
        while let chunk = try reader.read(upToCount: 16_384), !chunk.isEmpty {
            tail.append(chunk)
            if tail.count > 1_500 { tail = Data(tail.suffix(1_500)) }
        }
        process.waitUntilExit()
        let message = String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CommandResult(status: process.terminationStatus, message: message)
    }
}
