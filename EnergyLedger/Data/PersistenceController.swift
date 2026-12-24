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

    /// 当前进程是否拿到了 App Group 容器。
    /// 免费 Apple ID 签名 / 未包含 App Groups entitlement 的描述文件下为 false：
    /// 此时 SwiftData 自动降级到应用私有容器，保证 App 能正常启动，
    /// 但主 App 与后台 App Intent 不再共享数据库，自动记账链路不可用。
    static private(set) var isAppGroupAvailable: Bool = true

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
        let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppConfiguration.appGroupIdentifier
        )
        let hasAppGroup = groupURL != nil
        isAppGroupAvailable = hasAppGroup

        let config: ModelConfiguration
        if hasAppGroup {
            config = ModelConfiguration(
                AppConfiguration.storeName,
                schema: schema,
                groupContainer: .identifier(AppConfiguration.appGroupIdentifier),
                cloudKitDatabase: .none
            )
        } else {
            config = ModelConfiguration(
                AppConfiguration.storeName,
                schema: schema,
                cloudKitDatabase: .none
            )
        }
        do {
            return try ModelContainer(for: schema, configurations: config)
        } catch {
            // 异常恢复：将损坏的 store 移至备份名，再重建空库，避免 App 永久无法启动。
            quarantineCorruptedStore(in: groupURL)
            return try ModelContainer(for: schema, configurations: config)
        }
    }

    private static func quarantineCorruptedStore(in directory: URL?) {
        let fm = FileManager.default
        guard let storeDirectory = directory ?? fm.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return }
        let storeURL = storeDirectory.appendingPathComponent("\(AppConfiguration.storeName).store")
        guard fm.fileExists(atPath: storeURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupURL = storeDirectory.appendingPathComponent("\(AppConfiguration.storeName).store.corrupt-\(stamp)")
        try? fm.moveItem(at: storeURL, to: backupURL)
        for suffix in ["-wal", "-shm"] {
            let sidecar = storeDirectory.appendingPathComponent("\(AppConfiguration.storeName).store\(suffix)")
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
    }
}
