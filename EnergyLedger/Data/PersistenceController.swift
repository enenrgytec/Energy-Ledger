import Foundation
import SwiftData

/// 主 App 与 App Intent 共用的唯一 SwiftData 容器工厂。
///
/// App Intents 编入主 App Target，由快捷指令在主 App 进程内后台执行，
/// 因此主 App 与 Intent 天然共享同一沙盒与同一个 ModelContainer 单例，
/// 不需要（也不允许再使用）App Groups 容器 URL。
enum PersistenceController {
    static let schema = Schema([
        Transaction.self,
        Category.self,
        Budget.self,
        MonthlyBudget.self,
        CategoryBudget.self,
        MerchantRule.self,
        UserClassificationRule.self,
        ImportRecord.self,
        Account.self,
        PendingTransaction.self,
        CategoryPreference.self
    ])

    /// 进程内唯一 ModelContainer：主 App 与 App Intent 必须共用这一个实例，
    /// 避免双容器同时打开同一 store 造成锁定或并发写入冲突。
    /// 默认落盘于应用私有沙盒的 Application Support/EnergyLedger.store。
    static let shared: ModelContainer = {
        let config = ModelConfiguration(
            AppConfiguration.storeName,
            schema: schema,
            cloudKitDatabase: .none
        )
        do {
            return try ModelContainer(for: schema, configurations: config)
        } catch {
            // 异常恢复：将损坏的 store 移至备份名，再重建空库，避免 App 永久无法启动。
            quarantineCorruptedStore()
            do {
                return try ModelContainer(for: schema, configurations: config)
            } catch {
                fatalError("无法初始化 SwiftData 容器: \(error.localizedDescription)")
            }
        }
    }()

    /// 仅单元测试使用内存容器；生产路径一律返回 `shared`。
    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        if inMemory {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        return shared
    }

    private static func quarantineCorruptedStore() {
        let fm = FileManager.default
        guard let supportURL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let storeURL = supportURL.appendingPathComponent("\(AppConfiguration.storeName).store")
        guard fm.fileExists(atPath: storeURL.path) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupURL = supportURL.appendingPathComponent("\(AppConfiguration.storeName).store.corrupt-\(stamp)")
        try? fm.moveItem(at: storeURL, to: backupURL)
        for suffix in ["-wal", "-shm"] {
            let sidecar = supportURL.appendingPathComponent("\(AppConfiguration.storeName).store\(suffix)")
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
    }
}
