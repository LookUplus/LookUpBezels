import CryptoKit
import Foundation

struct AppleLicense: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let text: String

    static func read(from image: URL) throws -> Self? {
        let file = try FileHandle(forReadingFrom: image)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size >= 512 else { throw BezelError.unexpectedDownload }
        let footerStart = size - 512
        try file.seek(toOffset: footerStart)
        guard let footer = try file.read(upToCount: 512), footer.count == 512,
              footer.prefix(4) == Data("koly".utf8) else { throw BezelError.unexpectedDownload }

        // The UDIF footer points to a property list with the image's embedded resources.
        let offset = footer[216..<224].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let length = footer[224..<232].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0 else { return nil }
        guard offset <= footerStart, length <= footerStart - offset, length <= 32 * 1_024 * 1_024 else {
            throw BezelError.unexpectedDownload
        }
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: Int(length)), data.count == length,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let resources = plist["resource-fork"] as? [String: Any] else { throw BezelError.unexpectedDownload }
        return try readResources(resources)
    }

    private static func readResources(_ resources: [String: Any]) throws -> Self? {
        guard resources["LPic"] != nil else { return nil }
        var terms: [String: String] = [:]
        for kind in ["TEXT", "RTF "] {
            guard let records = resources[kind] as? [[String: Any]] else { continue }
            for record in records {
                guard let bytes = record["Data"] as? Data else { throw BezelError.unexpectedDownload }
                let text: String?
                if kind == "RTF " {
                    text = try plainText(fromRTF: bytes)
                } else {
                    text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .macOSRoman)
                }
                guard let text else { throw BezelError.diskImage("无法显示映像附带的 Apple 许可。") }
                let visible = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let key = visible.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !key.isEmpty { terms[key] = visible }
            }
        }
        guard !terms.isEmpty else { throw BezelError.diskImage("无法显示映像附带的 Apple 许可。") }

        let keys = terms.keys.sorted()
        let hash = SHA256.hash(data: Data(keys.joined(separator: "\u{001F}").utf8))
        let id = hash.map { String(format: "%02x", $0) }.joined()
        let text = keys.compactMap { terms[$0] }.joined(separator: "\n\n──────────\n\n")
        return Self(id: id, text: text)
    }

    private static func plainText(fromRTF data: Data) throws -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BezelTerms-\(UUID().uuidString).rtf")
        try data.write(to: file, options: [.withoutOverwriting])
        defer { try? FileManager.default.removeItem(at: file) }

        let textutil = Process()
        textutil.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        textutil.arguments = ["-convert", "txt", "-stdout", "-format", "rtf", file.path]
        let output = Pipe()
        textutil.standardOutput = output
        textutil.standardError = FileHandle.nullDevice
        try textutil.run()
        let text = try output.fileHandleForReading.readToEnd()
        textutil.waitUntilExit()
        guard textutil.terminationStatus == 0, let text else { return nil }
        return String(data: text, encoding: .utf8)
    }
}
