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
        let title = String(safeName.prefix(85)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let date = formatter.string(from: job.detectedAt)
        let suffix = job.id.uuidString.prefix(8).lowercased()
        return root.appendingPathComponent("\(title) - \(date) - \(suffix)", isDirectory: true)
    }
}

struct PSDInstaller: Sendable {
    let apple: AppleClient
    let location: DownloadLocation

    func install(_ job: DownloadJob, approvedLicenses: Set<String>) async throws -> DownloadReceipt {
        let files = FileManager.default
        let destination = location.folder(for: job)
        if files.fileExists(atPath: destination.path) {
            let count = try PSDArchive.files(in: destination).count
            guard count > 0 else { throw BezelError.noPhotoshopFiles }
            return DownloadReceipt(directoryName: destination.lastPathComponent, fileCount: count)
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
        for (index, asset) in job.product.assets.enumerated() {
            let downloaded = try await apple.download(asset)
            defer { try? files.removeItem(at: downloaded) }
            let archive = scratch.appendingPathComponent("package-\(index)").appendingPathExtension(asset.url.pathExtension)
            try files.moveItem(at: downloaded, to: archive)
            let output = job.product.assets.count == 1 ? prepared : prepared.appendingPathComponent("资源包 \(index + 1)")
            let name = asset.url.lastPathComponent
            count += try await Task.detached(priority: .utility) {
                try PSDArchive.extract(archive, fileName: name, into: output, scratch: scratch, approvedLicenses: approvedLicenses)
            }.value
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
            return try copyPSDs(in: expanded, to: destination)
        case "dmg":
            let license = try AppleLicense.read(from: source)
            if let license, !approvedLicenses.contains(license.id) { throw BezelError.licenseRequired(license) }
            return try withMountedImage(source, in: scratch, consent: license != nil) { mount in
                try copyPSDs(in: mount, to: destination)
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
        let header = try handle.read(upToCount: 26)
        return header?.count == 26 && header?.prefix(6) == Data([0x38, 0x42, 0x50, 0x53, 0, 1])
    }

    private static func copyPSDs(in root: URL, to destination: URL) throws -> Int {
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
            try manager.copyItem(at: source, to: target)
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
        let output = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        let message = String(decoding: output.suffix(1_500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CommandResult(status: process.terminationStatus, message: message)
    }
}
