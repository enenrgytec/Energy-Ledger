import Foundation
import SwiftData

/// 主 App 与 App Intent 共用的 SwiftData 容器工厂。
/// 使用 App Group 保证两个执行环境访问同一份持久化存储；所有写入均由调用方串行执行。
enum PersistenceController {
    static let schema = Schema([
        Transaction.self,
        Category.self,
        Budget.self,
        Account.self,
        PendingTransaction.self,
        CategoryPreference.self
    ])

    static let shared: ModelContainer = {
        do {
            return try makeContainer()
        } catch {
            fatalError("无法初始化 SwiftData 容器: \(error.localizedDescription)")
        }
    }()

    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        if inMemory {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            return try ModelContainer(for: schema, configurations: config)
        }
        let config = ModelConfiguration(
            AppConfiguration.storeName,
            schema: schema,
            groupContainer: .identifier(AppConfiguration.appGroupIdentifier),
            cloudKitDatabase: .none
        )
        do {
            return try ModelContainer(for: schema, configurations: config)
        } catch {
            // 异常恢复：将损坏的 store 移至备份名，再重建空库，避免 App 永久无法启动。
            quarantineCorruptedStore()
            return try ModelContainer(for: schema, configurations: config)
        }
    }

    private static func quarantineCorruptedStore() {
        guard let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppConfiguration.appGroupIdentifier
        ) else { return }
        let fm = FileManager.default
        let storeURL = groupURL.appendingPathComponent("\(AppConfiguration.storeName).store")
        guard fm.fileExists(atPath: storeURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupURL = groupURL.appendingPathComponent("\(AppConfiguration.storeName).store.corrupt-\(stamp)")
        try? fm.moveItem(at: storeURL, to: backupURL)
        for suffix in ["-wal", "-shm"] {
            let sidecar = groupURL.appendingPathComponent("\(AppConfiguration.storeName).store\(suffix)")
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
    }
}
