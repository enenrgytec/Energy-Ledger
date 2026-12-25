import Foundation
import CryptoKit

// MARK: - 编解码策略

enum BackupCoding {
    /// manifest.json / checksums.json：可读 JSON + ISO8601 日期
    static func manifestEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func manifestDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// data.json：日期用秒级时间戳（绝对瞬时、无时区歧义、精确往返）
    static func dataEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static func dataDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// 独立 JSON 导出：ISO8601 日期，便于人阅读与交换
    static func humanJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 仅 STORE 的 ZIP 写入器（.energybackup 容器）

/// 生成标准 ZIP（PKZIP STORE 方法 0，UTF-8 文件名）。无需第三方依赖，
/// 与系统解压、ZipArchiveReader.extractAll 完全兼容。
enum BackupZipWriter {
    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    static func archive(files: [(name: String, data: Data)], date: Date = Date()) -> Data {
        var out = Data()
        var central = Data()
        let (dosTime, dosDate) = dosStamp(date)
        for file in files {
            let nameData = Data(file.name.utf8)
            let payload = file.data
            let crc = crc32(payload)
            let offset = UInt32(out.count)
            let size = UInt32(payload.count)

            // Local file header
            appendU32(&out, 0x04034b50)
            appendU16(&out, 20)
            appendU16(&out, 0x0800) // UTF-8 文件名
            appendU16(&out, 0)      // STORE
            appendU16(&out, dosTime)
            appendU16(&out, dosDate)
            appendU32(&out, crc)
            appendU32(&out, size)
            appendU32(&out, size)
            appendU16(&out, UInt16(nameData.count))
            appendU16(&out, 0)
            out.append(nameData)
            out.append(payload)

            // Central directory entry
            appendU32(&central, 0x02014b50)
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0x0800)
            appendU16(&central, 0)
            appendU16(&central, dosTime)
            appendU16(&central, dosDate)
            appendU32(&central, crc)
            appendU32(&central, size)
            appendU32(&central, size)
            appendU16(&central, UInt16(nameData.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        let centralSize = UInt32(central.count)
        out.append(central)
        // End of central directory
        appendU32(&out, 0x06054b50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(files.count))
        appendU16(&out, UInt16(files.count))
        appendU32(&out, centralSize)
        appendU32(&out, centralOffset)
        appendU16(&out, 0)
        return out
    }

    private static func dosStamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 2026))
        let month = max(1, c.month ?? 1)
        let day = max(1, c.day ?? 1)
        let hour = c.hour ?? 0
        let minute = c.minute ?? 0
        let second = c.second ?? 0
        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    private static func appendU16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

// MARK: - .energybackup 打包 / 解包 / 校验

enum BackupArchive {
    /// 把快照打包为 `.energybackup` ZIP 容器：manifest.json + data.json + attachments/** + checksums.json
    static func pack(
        manifest: BackupManifest,
        document: BackupDataDocument,
        attachments: [String: Data],
        date: Date = Date()
    ) throws -> Data {
        for path in attachments.keys {
            guard path.hasPrefix(BackupFormat.attachmentsDirectory + "/"),
                  !path.hasPrefix("/"), !path.contains("..") else {
                throw BackupError.invalidRecord("非法附件路径：\(path)")
            }
        }
        let manifestData = try BackupCoding.manifestEncoder().encode(manifest)
        let dataData = try BackupCoding.dataEncoder().encode(document)

        var checksumFiles: [String: String] = [
            BackupFormat.manifestFile: BackupCoding.sha256Hex(manifestData),
            BackupFormat.dataFile: BackupCoding.sha256Hex(dataData)
        ]
        var files: [(name: String, data: Data)] = [
            (BackupFormat.manifestFile, manifestData),
            (BackupFormat.dataFile, dataData)
        ]
        for path in attachments.keys.sorted() {
            guard let payload = attachments[path] else { continue }
            checksumFiles[path] = BackupCoding.sha256Hex(payload)
            files.append((path, payload))
        }
        let checksums = BackupChecksums(algorithm: BackupFormat.checksumAlgorithm, files: checksumFiles)
        let checksumData = try BackupCoding.manifestEncoder().encode(checksums)
        files.append((BackupFormat.checksumsFile, checksumData))
        return BackupZipWriter.archive(files: files, date: date)
    }

    /// 解包 + 完整性校验 + manifest 一致性校验。
    static func unpack(_ data: Data) throws -> (manifest: BackupManifest, document: BackupDataDocument, attachments: [String: Data]) {
        let entries: [String: Data]
        do {
            entries = try ZipArchiveReader.extractAll(data: data)
        } catch let error as ZipArchiveError {
            throw BackupError.corruptArchive(error.localizedDescription)
        } catch {
            throw BackupError.corruptArchive("无法解压归档")
        }

        guard let checksumData = entries[BackupFormat.checksumsFile] else {
            throw BackupError.missingFile(BackupFormat.checksumsFile)
        }
        guard let manifestData = entries[BackupFormat.manifestFile] else {
            throw BackupError.missingFile(BackupFormat.manifestFile)
        }
        guard let dataData = entries[BackupFormat.dataFile] else {
            throw BackupError.missingFile(BackupFormat.dataFile)
        }

        let checksums: BackupChecksums
        let manifest: BackupManifest
        let document: BackupDataDocument
        do {
            checksums = try JSONDecoder().decode(BackupChecksums.self, from: checksumData)
        } catch {
            throw BackupError.corruptArchive("checksums.json 无法解析")
        }
        guard checksums.algorithm == BackupFormat.checksumAlgorithm else {
            throw BackupError.corruptArchive("不支持的校验算法：\(checksums.algorithm)")
        }
        guard checksums.files[BackupFormat.manifestFile] != nil,
              checksums.files[BackupFormat.dataFile] != nil else {
            throw BackupError.corruptArchive("checksums.json 缺少核心文件校验值")
        }
        // 先校验内容哈希（含 manifest / data / 附件），任何篡改立即拒绝；checksums.json 自身不参与自校验
        for path in entries.keys.sorted() where path != BackupFormat.checksumsFile {
            guard let expected = checksums.files[path] else {
                throw BackupError.unexpectedFile(path)
            }
            let actual = BackupCoding.sha256Hex(entries[path] ?? Data())
            guard actual == expected else {
                throw BackupError.checksumMismatch(path)
            }
        }
        for path in checksums.files.keys.sorted() where entries[path] == nil {
            throw BackupError.missingFile(path)
        }

        do {
            manifest = try BackupCoding.manifestDecoder().decode(BackupManifest.self, from: manifestData)
        } catch {
            throw BackupError.corruptArchive("manifest.json 无法解析")
        }
        guard manifest.backupFormatVersion == BackupFormat.backupFormatVersion else {
            throw BackupError.unsupportedBackupVersion(manifest.backupFormatVersion)
        }
        guard manifest.databaseSchemaVersion <= BackupFormat.databaseSchemaVersion,
              manifest.databaseSchemaVersion >= 1 else {
            throw BackupError.unsupportedSchemaVersion(manifest.databaseSchemaVersion)
        }
        do {
            document = try BackupCoding.dataDecoder().decode(BackupDataDocument.self, from: dataData)
        } catch {
            throw BackupError.corruptArchive("data.json 无法解析")
        }
        guard document.databaseSchemaVersion <= BackupFormat.databaseSchemaVersion else {
            throw BackupError.unsupportedSchemaVersion(document.databaseSchemaVersion)
        }
        guard document.formatVersion == BackupFormat.backupFormatVersion else {
            throw BackupError.unsupportedBackupVersion(document.formatVersion)
        }

        // 附件：只允许 attachments/images、attachments/audio、attachments/documents 下
        var attachments: [String: Data] = [:]
        for path in entries.keys where path.hasPrefix(BackupFormat.attachmentsDirectory + "/") {
            let allowed = path.hasPrefix(BackupFormat.imagesDirectory)
                || path.hasPrefix(BackupFormat.audioDirectory)
                || path.hasPrefix(BackupFormat.documentsDirectory)
            guard allowed else { throw BackupError.unexpectedFile(path) }
            attachments[path] = entries[path] ?? Data()
        }
        // 事件核对：manifest 与 data.json 的数量、附件引用必须一致
        let snapshot = BackupSnapshot(
            currency: document.currency,
            transactions: document.transactions,
            categories: document.categories,
            budgets: document.budgets,
            monthlyBudgets: document.monthlyBudgets,
            categoryBudgets: document.categoryBudgets,
            merchantRules: document.merchantRules,
            userClassificationRules: document.userClassificationRules,
            importRecords: document.importRecords,
            accounts: document.accounts,
            pendingTransactions: document.pendingTransactions,
            categoryPreferences: document.categoryPreferences,
            settings: document.settings,
            attachments: attachments
        )
        for (key, expected) in manifest.dataRecordCounts.sorted(by: { $0.key < $1.key }) {
            let actual = snapshot.recordCounts[key]
            guard actual == expected else {
                throw BackupError.manifestMismatch("\(key) 声明 \(expected) 条，实际 \(actual ?? 0) 条")
            }
        }
        for (key, expected) in manifest.attachmentCounts.sorted(by: { $0.key < $1.key }) {
            let actual = snapshot.attachmentCounts[key] ?? 0
            guard actual == expected else {
                throw BackupError.manifestMismatch("附件 \(key) 声明 \(expected) 个，实际 \(actual) 个")
            }
        }
        for pending in document.pendingTransactions {
            if let path = pending.screenshotAttachment {
                guard path.hasPrefix(BackupFormat.imagesDirectory), attachments[path] != nil else {
                    throw BackupError.missingFile(path)
                }
            }
        }
        return (manifest, document, attachments)
    }
}
