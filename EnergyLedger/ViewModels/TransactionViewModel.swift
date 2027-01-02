import Foundation
import SwiftData
import SwiftUI

enum TransactionFilter: String, CaseIterable, Identifiable {
    case all, expense, income, refund, transfer, review
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        case .transfer: return "转账"
        case .review: return "待核实"
        }
    }
}

enum TransactionSort: String, CaseIterable, Identifiable {
    case dateDesc, dateAsc, amountDesc, amountAsc
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dateDesc: return "时间最新"
        case .dateAsc: return "时间最早"
        case .amountDesc: return "金额从高到低"
        case .amountAsc: return "金额从低到高"
        }
    }
    var isAmountBased: Bool { self == .amountDesc || self == .amountAsc }
}

struct TransactionSection: Identifiable {
    let id: String
    let title: String
    let date: Date
    let items: [Transaction]
    /// 当日有效收入/支出（真实数据库 + 统一财务口径：退款冲减支出、转账与不计收支排除、待付款/失败排除）。
    var expense: Decimal = 0
    var income: Decimal = 0
    /// 账期分组（日期分组）才显示当日收支；「按金额排序」不是日期分组，不显示。
    var showsDailyTotals: Bool = true
}

/// 左滑删除后的可撤销快照：删除只移除 SwiftData 记录，撤销时按原始字段完整恢复（含原始分类/备注与计入标记）。
struct DeletedTransactionSnapshot: Identifiable, Sendable {
    let id: UUID
    let amount: Decimal
    let type: TransactionType
    let merchant: String
    let categoryID: UUID?
    let paymentMethod: String?
    let platform: String?
    let transactionDate: Date
    let createdAt: Date
    let remark: String?
    let transactionIdentifier: String?
    let source: String
    let status: TransactionStatus
    let isVerified: Bool
    let hasAmount: Bool
    let screenshotHash: String?
    let relatedTransactionID: UUID?
    let recognitionConfidence: Double
    let verificationStatus: VerificationStatus
    let ocrSummary: String?
    let reviewReason: String?
    let productName: String?
    let originalDescription: String?
    let originalCategory: String?
    let includeInIncomeExpense: Bool?
    let includeInBudget: Bool?
    let transferInAccount: String?
    let transferOutAccount: String?

    init(_ tx: Transaction) {
        id = tx.id
        amount = tx.amount
        type = tx.type
        merchant = tx.merchant
        categoryID = tx.categoryID
        paymentMethod = tx.paymentMethod
        platform = tx.platform
        transactionDate = tx.transactionDate
        createdAt = tx.createdAt
        remark = tx.remark
        transactionIdentifier = tx.transactionIdentifier
        source = tx.source
        status = tx.status
        isVerified = tx.isVerified
        hasAmount = tx.hasAmount
        screenshotHash = tx.screenshotHash
        relatedTransactionID = tx.relatedTransactionID
        recognitionConfidence = tx.recognitionConfidence
        verificationStatus = tx.verificationStatus
        ocrSummary = tx.ocrSummary
        reviewReason = tx.reviewReason
        productName = tx.productName
        originalDescription = tx.originalDescription
        originalCategory = tx.originalCategory
        includeInIncomeExpense = tx.includeInIncomeExpense
        includeInBudget = tx.includeInBudget
        transferInAccount = tx.transferInAccount
        transferOutAccount = tx.transferOutAccount
    }

    func makeTransaction() -> Transaction {
        Transaction(
            id: id,
            amount: amount,
            type: type,
            merchant: merchant,
            categoryID: categoryID,
            paymentMethod: paymentMethod,
            platform: platform,
            transactionDate: transactionDate,
            createdAt: createdAt,
            remark: remark,
            transactionIdentifier: transactionIdentifier,
            source: source,
            status: status,
            isVerified: isVerified,
            hasAmount: hasAmount,
            screenshotHash: screenshotHash,
            relatedTransactionID: relatedTransactionID,
            recognitionConfidence: recognitionConfidence,
            verificationStatus: verificationStatus,
            ocrSummary: ocrSummary,
            reviewReason: reviewReason,
            productName: productName,
            originalDescription: originalDescription,
            originalCategory: originalCategory,
            includeInIncomeExpense: includeInIncomeExpense,
            includeInBudget: includeInBudget,
            transferInAccount: transferInAccount,
            transferOutAccount: transferOutAccount
        )
    }
}

@MainActor
final class TransactionViewModel: ObservableObject {
    /// 每批大小（50~100 之间，2.7 取 60）
    static let pageSize = 60

    @Published var filter: TransactionFilter = .all
    @Published var searchText = ""
    @Published var sort: TransactionSort = .dateDesc
    @Published var useMonthFilter = false
    @Published var selectedMonth = Date()
    @Published var selectedCategoryID: UUID?
    @Published var sourceFilter: TransactionSourceKind?
    @Published var useDateRange = false
    @Published var startDate = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published var endDate = Date()
    @Published var sections: [TransactionSection] = []
    @Published var totalExpense: Decimal = 0
    @Published var totalIncome: Decimal = 0
    @Published var categories: [Category] = []
    @Published var preferences: [CategoryPreference] = []
    /// 最近一次左滑删除，用于「已删除，撤销」提示条
    @Published var lastDeleted: DeletedTransactionSnapshot?
    /// 当前已从数据库加载到内存的账单条数（首屏只含当前月份 / 首批 60 条）
    @Published private(set) var loadedCount = 0
    /// 是否还有更早的历史账单可继续分页加载
    @Published private(set) var hasMoreHistory = false
    @Published private(set) var isLoadingMore = false

    private(set) var categoryByID: [UUID: Category] = [:]
    private(set) var lastRefreshDuration: TimeInterval = 0
    private(set) var refreshCount = 0
    private(set) var cacheHitRefreshCount = 0
    private(set) var lastCacheHit = false
    private(set) var fullScanMode = false

    private var context: ModelContext?
    private var undoCancellation: Task<Void, Never>?

    /// 已加载到内存的账单（默认浏览模式 = 当前月份首屏 + 历史分页；全量模式 = 全部）
    private var loaded: [Transaction] = []
    private var loadedIDs: Set<UUID> = []
    /// 缓存快照（一次读取、单次聚合）
    private var cachedAll: [Transaction] = []
    private var dailyTotals: [Date: DailyFinanceTotals] = [:]
    private var cachedTotalExpense: Decimal = 0
    private var cachedTotalIncome: Decimal = 0
    private var dataVersion = -1
    private var didInitialLoad = false

    /// 全量扫描模式：筛选 / 搜索 / 按金额排序 / 显式日期条件需要完整结果集；默认浏览走分页。
    var usesFullScan: Bool {
        filter != .all || selectedCategoryID != nil || sourceFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sort.isAmountBased || useMonthFilter || useDateRange
    }

    func bind(_ context: ModelContext) {
        let sameContext = self.context === context
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        // Tab 再次出现时：数据版本未变且已加载过 → 直接复用内存状态，不查库、不重建（缓存命中 0 开销）
        if sameContext, didInitialLoad, dataVersion == LedgerDataVersion.current {
            return
        }
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let state = LedgerPerformance.begin(.transactionRefresh)
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            LedgerPerformance.end(.transactionRefresh, state)
            lastRefreshDuration = CFAbsoluteTimeGetCurrent() - started
            refreshCount += 1
        }

        let loadResult = LedgerDataCache.shared.loadIfNeeded(context: context)
        let cache = loadResult.loaded
        let hit = loadResult.hit && didInitialLoad
        lastCacheHit = hit
        if hit { cacheHitRefreshCount += 1 }

        categories = cache.categories
        categoryByID = cache.categoryByID
        preferences = cache.preferences
        dailyTotals = cache.dailyTotals
        cachedAll = cache.transactions
        cachedTotalExpense = cache.totalExpense
        cachedTotalIncome = cache.totalIncome
        dataVersion = cache.fingerprint

        if usesFullScan {
            fullScanMode = true
            loaded = cache.transactions
            loadedIDs = Set(loaded.map(\.id))
            hasMoreHistory = false
        } else {
            fullScanMode = false
            reloadFirstPages(context: context)
        }
        recomputeSections()
        didInitialLoad = true
    }

    // MARK: - 分页（当前月份优先 + 历史每批 60 条）

    /// 首次加载：只查询当前自然月（Predicate + 排序 + fetchLimit）；
    /// 若不足一页则以每批 60 条向更早历史补齐（短账本仍完整显示）；
    /// 若当前月没有任何账单（例如只导入了历史台账），回退为最新一页，仍保持分页。
    private func reloadFirstPages(context: ModelContext) {
        let calendar = Calendar.current
        let limit = Self.pageSize
        let month = FinanceCalculationService.monthInterval(for: Date(), calendar: calendar)
        var page = TransactionRepository.fetchRange(month, limit: limit, sortedDescending: true, in: context)
        loaded = []
        loadedIDs = []
        if page.isEmpty {
            page = TransactionRepository.fetchPage(before: Date.distantFuture, limit: limit, in: context)
        }
        appendResolvingOldestDay(page, calendar: calendar, context: context)

        var guardCount = 0
        while loaded.count < limit, guardCount < 64 {
            guardCount += 1
            guard let oldest = loaded.last else { break }
            let cursor = calendar.startOfDay(for: oldest.transactionDate)
            let remaining = max(1, limit - loaded.count)
            let older = TransactionRepository.fetchPage(before: cursor, limit: remaining, in: context)
            if older.isEmpty { break }
            appendResolvingOldestDay(older, calendar: calendar, context: context)
            if older.count < remaining { break }
        }
        updateHistoryFlag(calendar: calendar, context: context)
    }

    /// 追加一页：若最旧一条所在日期被 fetchLimit 截断，补查该日全部账单，保证日期分组与当日汇总完整。
    private func appendResolvingOldestDay(_ page: [Transaction], calendar: Calendar, context: ModelContext) {
        guard !page.isEmpty else { return }
        var items = page
        if let oldest = page.last {
            let day = calendar.startOfDay(for: oldest.transactionDate)
            let interval = FinanceCalculationService.dayInterval(for: day, calendar: calendar)
            let dayAll = TransactionRepository.fetchDay(interval, in: context)
            var seen = Set(items.map(\.id))
            for tx in dayAll where !seen.contains(tx.id) && !loadedIDs.contains(tx.id) {
                items.append(tx)
                seen.insert(tx.id)
            }
        }
        for tx in items where !loadedIDs.contains(tx.id) {
            loaded.append(tx)
            loadedIDs.insert(tx.id)
        }
        loaded.sort { $0.transactionDate > $1.transactionDate }
    }

    private func updateHistoryFlag(calendar: Calendar, context: ModelContext) {
        if let oldest = loaded.last {
            let cursor = calendar.startOfDay(for: oldest.transactionDate)
            hasMoreHistory = TransactionRepository.hasAny(before: cursor, in: context)
        } else {
            hasMoreHistory = false
        }
    }

    /// 滚动到历史边界时加载上一批账单（每批 60 条，按完整自然日补齐）。
    func loadNextPage() {
        guard let context, !fullScanMode, hasMoreHistory, !isLoadingMore else { return }
        let state = LedgerPerformance.begin(.transactionPage)
        isLoadingMore = true
        defer {
            isLoadingMore = false
            LedgerPerformance.end(.transactionPage, state)
        }
        let calendar = Calendar.current
        let cursor = loaded.last.map { calendar.startOfDay(for: $0.transactionDate) } ?? Date()
        let page = TransactionRepository.fetchPage(before: cursor, limit: Self.pageSize, in: context)
        guard !page.isEmpty else {
            hasMoreHistory = false
            return
        }
        appendResolvingOldestDay(page, calendar: calendar, context: context)
        updateHistoryFlag(calendar: calendar, context: context)
        recomputeSections()
    }

    // MARK: - 过滤 / 排序 / 分组

    private func applyFilters(to source: [Transaction]) -> [Transaction] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let calendar = Calendar.current
        let monthRange: ClosedRange<Date>? = useMonthFilter
            ? FinanceCalculationService.monthRange(for: selectedMonth, calendar: calendar)
            : nil
        let rangeStart: Date? = useDateRange ? calendar.startOfDay(for: startDate) : nil
        let rangeEnd: Date? = useDateRange ? calendar.startOfDay(for: endDate).addingTimeInterval(86400 - 0.001) : nil
        let hasValidRange: Bool = {
            guard let rangeStart, let rangeEnd else { return false }
            return rangeStart <= rangeEnd
        }()
        let selectedType = filter
        let categoryFilter = selectedCategoryID
        let sourceKindFilter = sourceFilter

        return source.filter { tx in
            guard tx.status != .failed else { return false }
            switch selectedType {
            case .all: break
            case .expense: if tx.type != .expense { return false }
            case .income: if tx.type != .income { return false }
            case .refund: if tx.type != .refund { return false }
            case .transfer: if tx.type != .transfer { return false }
            case .review: if tx.verificationStatus != .needsReview { return false }
            }
            if let sourceKindFilter, tx.sourceKind != sourceKindFilter { return false }
            if let categoryFilter, tx.categoryID != categoryFilter { return false }
            if let monthRange, !monthRange.contains(tx.transactionDate) { return false }
            if hasValidRange, let rangeStart, let rangeEnd {
                if tx.transactionDate < rangeStart || tx.transactionDate > rangeEnd { return false }
            }
            if !query.isEmpty {
                let merchant = tx.merchant.lowercased()
                let remark = (tx.remark ?? "").lowercased()
                let product = (tx.productName ?? "").lowercased()
                let platform = (tx.platform ?? "").lowercased()
                let method = (tx.paymentMethod ?? "").lowercased()
                let identifier = (tx.transactionIdentifier ?? "").lowercased()
                let categoryName = tx.categoryID.flatMap { categoryByID[$0]?.name }?.lowercased() ?? ""
                guard merchant.contains(query) || remark.contains(query) || product.contains(query)
                    || platform.contains(query) || method.contains(query)
                    || identifier.contains(query) || categoryName.contains(query) else { return false }
            }
            return true
        }
    }

    private func recomputeSections() {
        let calendar = Calendar.current
        let displayed = applyFilters(to: loaded)
        let hasActiveFilters = filter != .all || selectedCategoryID != nil || sourceFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || useMonthFilter || useDateRange
        if hasActiveFilters {
            // 有筛选/搜索时 usesFullScan 为真，displayed 已覆盖全量匹配账单；合计仍走统一财务口径
            let fullMatching = fullScanMode ? displayed : applyFilters(to: cachedAll)
            let totals = FinanceCalculationService.calculateRangeSummary(
                transactions: fullMatching,
                in: Date.distantPast...Date.distantFuture
            )
            totalExpense = totals.totalExpense
            totalIncome = totals.totalIncome
        } else {
            // 无筛选：合计直接复用缓存单次聚合结果（O(1)），刷新不再全表重算
            totalExpense = cachedTotalExpense
            totalIncome = cachedTotalIncome
        }
        loadedCount = loaded.count

        let sorted: [Transaction]
        switch sort {
        case .dateDesc: sorted = displayed.sorted { $0.transactionDate > $1.transactionDate }
        case .dateAsc: sorted = displayed.sorted { $0.transactionDate < $1.transactionDate }
        case .amountDesc: sorted = displayed.sorted { $0.amount > $1.amount }
        case .amountAsc: sorted = displayed.sorted { $0.amount < $1.amount }
        }

        if sort.isAmountBased {
            sections = sorted.isEmpty ? [] : [TransactionSection(id: "amount", title: "按金额排序", date: Date(), items: sorted, showsDailyTotals: false)]
            return
        }

        var grouped: [Date: [Transaction]] = [:]
        grouped.reserveCapacity(64)
        for tx in sorted {
            grouped[calendar.startOfDay(for: tx.transactionDate), default: []].append(tx)
        }
        let days = grouped.keys.sorted(by: sort == .dateDesc ? (>) : (<))
        // 每个日期分组标题右侧的当日收支：来自统一财务口径的按日单次聚合（与统计页面同一天结果一致），
        // 不受列表筛选/分页影响；O(1) 查表，不再为每一天重新扫描全部账单。
        sections = days.map { day in
            let dayTotals = dailyTotals[day]
            return TransactionSection(
                id: LedgerFormatters.dayID(day),
                title: LedgerFormatters.monthDayWeekday.string(from: day),
                date: day,
                items: grouped[day] ?? [],
                expense: dayTotals?.expense ?? 0,
                income: dayTotals?.income ?? 0,
                showsDailyTotals: true
            )
        }
    }

    func resetFilters() {
        filter = .all
        selectedCategoryID = nil
        sourceFilter = nil
        useMonthFilter = false
        useDateRange = false
        searchText = ""
        refresh()
    }

    func delete(_ transaction: Transaction) {
        guard let context else { return }
        try? TransactionService.delete(transaction, context: context)
        refresh()
    }

    /// 左滑直接删除：立即从数据库移除并刷新页面/预算/统计，同时保留快照供「撤销」恢复。
    func deleteWithUndo(_ transaction: Transaction) {
        guard let context else { return }
        let snapshot = DeletedTransactionSnapshot(transaction)
        try? TransactionService.delete(transaction, context: context)
        refresh()
        lastDeleted = snapshot
        undoCancellation?.cancel()
        undoCancellation = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.lastDeleted = nil }
        }
    }

    func undoDelete() {
        guard let snapshot = lastDeleted, let context else { return }
        undoCancellation?.cancel()
        let restored = snapshot.makeTransaction()
        context.insert(restored)
        try? context.save()
        NotificationCenter.postLedgerDidChange()
        lastDeleted = nil
        refresh()
    }

    func dismissUndo() {
        undoCancellation?.cancel()
        lastDeleted = nil
    }

    func updateCategory(of transaction: Transaction, to categoryID: UUID, applyToFuture: Bool = true) {
        guard let context else { return }
        transaction.categoryID = categoryID
        transaction.verificationStatus = .edited
        transaction.isVerified = true
        TransactionService.saveCategoryPreference(merchant: transaction.merchant, categoryID: categoryID, applyToFuture: applyToFuture, context: context)
        NotificationCenter.postLedgerDidChange()
        refresh()
    }

    func notes(for transaction: Transaction) -> String {
        var parts: [String] = [transaction.type.displayName]
        parts.append(categoryName(for: transaction.categoryID) ?? "未分类")
        if let method = transaction.paymentMethod, !method.isEmpty { parts.append(method) }
        return parts.joined(separator: " · ")
    }

    func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categoryByID[id]?.name
    }

    func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return categoryByID[id]
    }
}
