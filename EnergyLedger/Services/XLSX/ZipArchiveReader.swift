import Foundation
import Compression

enum ZipArchiveError: LocalizedError {
    case invalidArchive
    case unsupported(String)
    case limitsExceeded(String)
    case corruptEntry(String)
    case decompressionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "不是有效的 XLSX/ZIP 文件"
        case .unsupported(let reason): return "不支持的压缩格式：\(reason)"
        case .limitsExceeded(let reason): return "文件超出安全限制：\(reason)"
        case .corruptEntry(let name): return "压缩包条目损坏：\(name)"
        case .decompressionFailed(let name): return "解压失败：\(name)"
        }
    }
}

/// 最小化 ZIP 读取器：仅使用系统公开 Compression 框架解压 DEFLATE/STORE，不执行任何宏、公式或外部链接。
/// 只读取中央目录中声明的条目，并强制限制条目数量、单条目大小与总解压体积，防止 ZIP 炸弹。
enum ZipArchiveReader {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralSignature: UInt32 = 0x02014b50
    private static let localSignature: UInt32 = 0x04034b50

    /// XLSX 读取：只解压 XML / rels 条目（既有行为）。
    static func extract(
        data: Data,
        maxEntries: Int = 512,
        maxEntrySize: Int = 40 * 1024 * 1024,
        maxTotalSize: Int = 120 * 1024 * 1024
    ) throws -> [String: Data] {
        try extractInternal(
            data: data, includeAll: false,
            maxEntries: maxEntries, maxEntrySize: maxEntrySize, maxTotalSize: maxTotalSize
        )
    }

    /// 完整备份（.energybackup）读取：解压全部文件条目（目录条目自动跳过）。
    static func extractAll(
        data: Data,
        maxEntries: Int = 4096,
        maxEntrySize: Int = 64 * 1024 * 1024,
        maxTotalSize: Int = 256 * 1024 * 1024
    ) throws -> [String: Data] {
        try extractInternal(
            data: data, includeAll: true,
            maxEntries: maxEntries, maxEntrySize: maxEntrySize, maxTotalSize: maxTotalSize
        )
    }

    private static func extractInternal(
        data: Data,
        includeAll: Bool,
        maxEntries: Int,
        maxEntrySize: Int,
        maxTotalSize: Int
    ) throws -> [String: Data] {
        guard data.count >= 22 else { throw ZipArchiveError.invalidArchive }
        let bytes = data
        guard let eocd = findEOCD(in: bytes) else { throw ZipArchiveError.invalidArchive }
        let entryCount = u16(bytes, eocd + 10)
        let centralSize = Int(u32(bytes, eocd + 12))
        let centralOffset = Int(u32(bytes, eocd + 16))
        guard entryCount != 0xFFFF, centralOffset != 0xFFFF_FFFF, centralSize != 0xFFFF_FFFF else {
            throw ZipArchiveError.unsupported("ZIP64")
        }
        guard entryCount >= 0, entryCount <= maxEntries else {
            throw ZipArchiveError.limitsExceeded("条目数量 \(entryCount) 超过 \(maxEntries)")
        }
        guard centralOffset >= 0, centralSize >= 0, centralOffset + centralSize <= bytes.count else {
            throw ZipArchiveError.invalidArchive
        }

        var cursor = centralOffset
        var totalUncompressed = 0
        var result: [String: Data] = [:]

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, u32(bytes, cursor) == centralSignature else {
                throw ZipArchiveError.invalidArchive
            }
            let flags = u16(bytes, cursor + 8)
            let method = u16(bytes, cursor + 10)
            let compressedSize = Int(u32(bytes, cursor + 20))
            let uncompressedSize = Int(u32(bytes, cursor + 24))
            let nameLen = u16(bytes, cursor + 28)
            let extraLen = u16(bytes, cursor + 30)
            let commentLen = u16(bytes, cursor + 32)
            let localOffset = Int(u32(bytes, cursor + 42))
            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { throw ZipArchiveError.invalidArchive }
            let nameData = bytes.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            cursor = nameEnd + extraLen + commentLen

            guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("..") else {
                throw ZipArchiveError.unsupported("非法条目路径")
            }
            // 目录条目（以 / 结尾）不承载数据，直接跳过
            if name.hasSuffix("/") { continue }
            guard flags & 0x1 == 0 else { throw ZipArchiveError.unsupported("加密压缩包") }
            guard compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF else {
                throw ZipArchiveError.unsupported("ZIP64 条目")
            }
            guard uncompressedSize >= 0, uncompressedSize <= maxEntrySize else {
                throw ZipArchiveError.limitsExceeded("\(name) 解压后超过大小限制")
            }
            totalUncompressed += uncompressedSize
            guard totalUncompressed <= maxTotalSize else {
                throw ZipArchiveError.limitsExceeded("总解压体积超过 \(maxTotalSize / 1024 / 1024)MB")
            }

            // XLSX 只解压 XML / rels；完整备份模式解压全部条目
            let needed = includeAll || name.hasSuffix(".xml") || name.hasSuffix(".rels")
            guard needed else { continue }
            guard method == 0 || method == 8 else {
                throw ZipArchiveError.unsupported("压缩方法 \(method)")
            }
            guard localOffset >= 0, localOffset + 30 <= bytes.count, u32(bytes, localOffset) == localSignature else {
                throw ZipArchiveError.corruptEntry(name)
            }
            let localNameLen = u16(bytes, localOffset + 26)
            let localExtraLen = u16(bytes, localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataStart >= 0, dataEnd <= bytes.count else { throw ZipArchiveError.corruptEntry(name) }
            let payload = bytes.subdata(in: dataStart..<dataEnd)
            if method == 0 {
                guard payload.count == uncompressedSize else { throw ZipArchiveError.corruptEntry(name) }
                result[name] = payload
            } else {
                guard uncompressedSize > 0 else { result[name] = Data(); continue }
                result[name] = try inflateRaw(payload, expectedSize: uncompressedSize, name: name)
            }
        }
        return result
    }

    private static func findEOCD(in data: Data) -> Int? {
        let minimum = max(0, data.count - 65_557)
        var index = data.count - 22
        while index >= minimum {
            if u32(data, index) == eocdSignature { return index }
            index -= 1
        }
        return nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return Int(data[offset]) | (Int(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int, name: String) throws -> Data {
        var output = Data(count: expectedSize)
        let decoded: Int = compressed.withUnsafeBytes { sourceRaw in
            output.withUnsafeMutableBytes { destRaw in
                guard let source = sourceRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dest = destRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dest, expectedSize, source, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded > 0 else { throw ZipArchiveError.decompressionFailed(name) }
        return output.prefix(decoded)
    }
}
