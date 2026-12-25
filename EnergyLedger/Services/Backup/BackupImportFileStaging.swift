import Foundation

/// 外部备份文件读取与暂存。
///
/// 文件选择器返回的 URL 可能来自 iCloud Drive、iPhone「文件」App 或第三方 File Provider：
/// 1. 防御性开启 `startAccessingSecurityScopedResource()`（`asCopy: true` 返回的副本通常已无需授权）；
/// 2. 通过 `NSFileCoordinator` 协调读取（触发 iCloud 未下载文件的下载，避免读到其他 App 正在写入的半成品）；
/// 3. 读取后把字节复制到 App 自己的临时目录，随后立即在 `defer` 中释放安全作用域访问权限；
/// 4. 之后的格式识别与解析只针对沙盒内的临时副本，不再依赖外部 URL 是否仍可访问。
enum BackupImportFileStaging {
    struct StagedImport {
        let originalURL: URL
        let stagedURL: URL
        let fileName: String
        let byteCount: Int
        let data: Data
    }

    private static let folderName = "EnergyLedgerImport"

    static func stage(url: URL, now: Date = Date()) throws -> StagedImport {
        let fileManager = FileManager.default
        let fileName = url.lastPathComponent.isEmpty ? "backup.json" : url.lastPathComponent
        let stagingRoot = fileManager.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        do {
            try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        } catch {
            throw BackupError.fileReadFailed("无法创建应用临时目录：\(error.localizedDescription)")
        }
        cleanupOldStaging(in: stagingRoot, now: now, fileManager: fileManager)

        let stagedURL = stagingRoot.appendingPathComponent("\(UUID().uuidString)-\(sanitized(fileName))")
        let staged = try copyIntoTemporaryDirectory(
            url: url, fileName: fileName, stagedURL: stagedURL, fileManager: fileManager
        )
        // 此时安全作用域访问权限已在 copyIntoTemporaryDirectory 返回前释放，只读沙盒内副本
        let data: Data
        do {
            data = try Data(contentsOf: staged)
        } catch {
            try? fileManager.removeItem(at: staged)
            throw BackupError.fileReadFailed("读取临时副本失败：\(error.localizedDescription)")
        }
        return StagedImport(
            originalURL: url,
            stagedURL: staged,
            fileName: fileName,
            byteCount: data.count,
            data: data
        )
    }

    // MARK: - 复制到临时目录（内部开启并释放 security-scoped 权限）

    private static func copyIntoTemporaryDirectory(
        url: URL,
        fileName: String,
        stagedURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw BackupError.fileReadFailed("文件不存在或已被移动：\(fileName)")
        }
        if isDirectory.boolValue {
            throw BackupError.fileReadFailed("所选项目是文件夹，不是备份文件")
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize, size > BackupError.maxImportFileSize {
            throw BackupError.fileTooLarge(size)
        }

        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            do {
                let data = try Data(contentsOf: readableURL, options: [.mappedIfSafe])
                guard data.count <= BackupError.maxImportFileSize else {
                    throw BackupError.fileTooLarge(data.count)
                }
                try data.write(to: stagedURL, options: [.atomic])
            } catch {
                copyError = error
            }
        }
        if let copyError {
            try? fileManager.removeItem(at: stagedURL)
            if let backup = copyError as? BackupError { throw backup }
            throw BackupError.fileReadFailed(copyError.localizedDescription)
        }
        if let coordinationError, !fileManager.fileExists(atPath: stagedURL.path) {
            throw BackupError.fileReadFailed(coordinationError.localizedDescription)
        }
        guard fileManager.fileExists(atPath: stagedURL.path) else {
            throw BackupError.fileReadFailed("未能把文件复制到应用临时目录，请重试或确认文件已在「文件」App 中下载完成")
        }
        return stagedURL
    }

    /// 清理 24 小时前的临时导入副本，避免长期占用空间。
    private static func cleanupOldStaging(in root: URL, now: Date, fileManager: FileManager) {
        guard let items = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        for item in items {
            let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let date = values?.contentModificationDate ?? values?.creationDate ?? now
            if now.timeIntervalSince(date) > 24 * 3600 {
                try? fileManager.removeItem(at: item)
            }
        }
    }

    private static func sanitized(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0").union(.controlCharacters)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = cleaned.isEmpty ? "backup" : cleaned
        return String(fallback.prefix(80))
    }
}
