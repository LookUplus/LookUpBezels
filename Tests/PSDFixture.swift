import Foundation

enum PSDFixture {
    private static let header = Data([
        0x38, 0x42, 0x50, 0x53, 0, 1,  // 8BPS, version 1
        0, 0, 0, 0, 0, 0,              // Reserved
        0, 3,                          // Three channels
        0, 0, 0, 1, 0, 0, 0, 1,        // Height and width
        0, 8, 0, 3                     // Eight bits per channel, RGB
    ])

    static let rgb: Data = {
        var data = header
        data.append(Data(repeating: 0, count: 12))  // Empty color, resource and layer sections
        data.append(contentsOf: [0, 0, 0x12, 0x34, 0x56])  // Raw merged RGB pixel
        return data
    }()

    private static let layerPayload: Data = {
        var layerInfo = Data([0, 1])  // One layer
        layerInfo.append(contentsOf: [
            0, 0, 0, 0, 0, 0, 0, 0,  // Top and left
            0, 0, 0, 1, 0, 0, 0, 1,  // Bottom and right
            0, 3                     // Three channel records
        ])
        for channel in UInt8(0)...2 {
            layerInfo.append(contentsOf: [0, channel, 0, 0, 0, 3])
        }
        layerInfo.append(contentsOf: "8BIMnorm".utf8)
        layerInfo.append(contentsOf: [
            255, 0, 0, 0,            // Opaque, unclipped, no flags
            0, 0, 0, 12,             // Extra data size
            0, 0, 0, 0, 0, 0, 0, 0,  // No mask or blending ranges
            3, 0x52, 0x47, 0x42      // Pascal layer name "RGB"
        ])
        for pixel: UInt8 in [0x12, 0x34, 0x56] {
            layerInfo.append(contentsOf: [0, 0, pixel])  // Raw channel data
        }
        layerInfo.append(0)  // Pad the layer information to an even length
        return layerInfo
    }()

    static let layered: Data = {
        var layerAndMask = lengthPrefixed(layerPayload)
        layerAndMask.append(contentsOf: [0, 0, 0, 0])  // No global layer mask
        return layerOnlyFile(section: layerAndMask)
    }()

    static let taggedLayers: Data = {
        var section = Data(repeating: 0, count: 8)  // Empty main layer info and global mask
        section.append(contentsOf: "8BIMLayr".utf8)
        section.append(lengthPrefixed(layerPayload))
        let padding = (4 - layerPayload.count % 4) % 4
        section.append(Data(repeating: 0, count: padding))
        return layerOnlyFile(section: section)
    }()

    private static func layerOnlyFile(section: Data) -> Data {
        var data = header
        data.append(Data(repeating: 0, count: 8))  // Empty color and resource sections
        data.append(lengthPrefixed(section))
        return data  // No merged composite
    }

    private static func lengthPrefixed(_ section: Data) -> Data {
        var length = UInt32(section.count).bigEndian
        return withUnsafeBytes(of: &length) { Data($0) } + section
    }
}
