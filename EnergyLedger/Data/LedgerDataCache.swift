import Foundation
import SwiftData

/// 账单数据版本号：任何写入/修改/删除/导入/恢复都会递增，用于精准缓存失效与刷新去重。
enum LedgerDataVersion {
    private static let lock = NSLock()
    private static var counter = 0

    static var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return counter
    }

    static func bump() {
        lock.lock()
        counter += 1
        lock.unlock()
    }
}

extension NotificationCenter {
    /// 账单变更统一出口：先递增数据版本（让所有缓存失效），再广播 .ledgerTransactionsDidChange。
    static func postLedgerDidChange() {
        LedgerDataVersion.bump()
        NotificationCenter.default.post(name: .ledgerTransactionsDidChange, object: nil)
    }
}

/// 账本读取缓存：每个数据版本只完整读取一次数据库，并做 O(N) 单次聚合：
/// - 分类字典（避免列表每行线性查找分类）
/// - 每日有效收支（静态日汇总，替代「每天扫一遍全部账单」的 O(天数 × N) 计算）
/// - 全量有效收支合计
/// 切换 Tab 时若数据版本未变直接命中缓存，不再查询数据库；新增/删除/修改/导入后版本递增自动失效。
/// 用弱引用持有产生缓存的 ModelContext：上下文释放或切换后必然重新读取，避免地址复用导致的陈旧命中。
final class LedgerDataCache: @unchecked Sendable {
    static let shared = LedgerDataCache()

    struct Loaded {
        let fingerprint: Int
        let contextID: ObjectIdentifier
        let transactions: [Transaction]
        let categories: [Category]
        let categoryByID: [UUID: Category]
        let preferences: [CategoryPreference]
        let dailyTotals: [Date: DailyFinanceTotals]
        let totalExpense: Decimal
        let totalIncome: Decimal
    }

    private let lock = NSLock()
    private var stored: Loaded?
    private weak var cachedContext: ModelContext?
    private var reloadCounter = 0
    private var lastDuration: TimeInterval = 0
    private var lastCount = 0

    var current: Loaded? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    var reloadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reloadCounter
    }

    var lastLoadDuration: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return lastDuration
    }

    var lastLoadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return lastCount
    }

    /// 命中缓存时直接返回；版本变化、上下文切换/释放时只重新读取一次。
    func loadIfNeeded(context: ModelContext, calendar: Calendar = .current) -> (loaded: Loaded, hit: Bool) {
        let fingerprint = LedgerDataVersion.current
        let contextID = ObjectIdentifier(context)
        lock.lock()
        if let loaded = stored, loaded.fingerprint == fingerprint,
           loaded.contextID == contextID, cachedContext === context {
            lock.unlock()
            return (loaded, true)
        }
        lock.unlock()

        let state = LedgerPerformance.begin(.cacheReload)
        defer { LedgerPerformance.end(.cacheReload, state) }
        let started = CFAbsoluteTimeGetCurrent()
        let transactions = TransactionRepository.fetchAll(in: context)
        let categories = CategoryRepository.fetchAll(in: context)
        var categoryByID: [UUID: Category] = [:]
        categoryByID.reserveCapacity(categories.count)
        for category in categories { categoryByID[category.id] = category }
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        let dailyTotals = FinanceCalculationService.dailyTotals(transactions: transactions, calendar: calendar)
        let totals = FinanceCalculationService.calculateRangeSummary(
            transactions: transactions,
            in: Date.distantPast...Date.distantFuture
        )
        let loaded = Loaded(
            fingerprint: fingerprint,
            contextID: contextID,
            transactions: transactions,
            categories: categories,
            categoryByID: categoryByID,
            preferences: preferences,
            dailyTotals: dailyTotals,
            totalExpense: totals.totalExpense,
            totalIncome: totals.totalIncome
        )
        let duration = CFAbsoluteTimeGetCurrent() - started
        lock.lock()
        stored = loaded
        cachedContext = context
        reloadCounter += 1
        lastDuration = duration
        lastCount = transactions.count
        lock.unlock()
        return (loaded, false)
    }

    /// 仅失效，不改变数据版本（用于测试或强制重建）。
    func invalidate() {
        lock.lock()
        stored = nil
        cachedContext = nil
        lock.unlock()
    }

    func resetForTesting() {
        lock.lock()
        stored = nil
        cachedContext = nil
        reloadCounter = 0
        lastDuration = 0
        lastCount = 0
        lock.unlock()
    }
}
