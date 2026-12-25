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
    /// 账单页顶部「当日收支汇总」的日期，默认今天；切换日期或自然日变化后自动刷新。
    @Published var summaryDate = Calendar.current.startOfDay(for: Date())
    @Published var dayExpense: Decimal = 0
    @Published var dayIncome: Decimal = 0
    @Published var dayNet: Decimal = 0
    @Published var dayTransactionCount: Int = 0

    private var context: ModelContext?
    private var undoCancellation: Task<Void, Never>?
    private var trackedToday = Calendar.current.startOfDay(for: Date())

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let all = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)
        preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []

        var items = all.filter { $0.status != .failed }

        switch filter {
        case .all: break
        case .expense: items = items.filter { $0.type == .expense }
        case .income: items = items.filter { $0.type == .income }
        case .refund: items = items.filter { $0.type == .refund }
        case .transfer: items = items.filter { $0.type == .transfer }
        case .review: items = items.filter { $0.verificationStatus == .needsReview }
        }

        if let sourceFilter {
            items = items.filter { $0.sourceKind == sourceFilter }
        }
        if let selectedCategoryID {
            items = items.filter { $0.categoryID == selectedCategoryID }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
            items = items.filter { tx in
                tx.merchant.lowercased().contains(query)
                    || (tx.remark ?? "").lowercased().contains(query)
                    || (tx.productName ?? "").lowercased().contains(query)
                    || (tx.platform ?? "").lowercased().contains(query)
                    || (tx.paymentMethod ?? "").lowercased().contains(query)
                    || (tx.transactionIdentifier ?? "").lowercased().contains(query)
                    || (tx.categoryID.flatMap { names[$0] } ?? "").lowercased().contains(query)
            }
        }

        let calendar = Calendar.current
        if useMonthFilter {
            let range = FinanceCalculationService.monthRange(for: selectedMonth, calendar: calendar)
            items = items.filter { range.contains($0.transactionDate) }
        }
        if useDateRange {
            let start = calendar.startOfDay(for: startDate)
            let end = calendar.startOfDay(for: endDate).addingTimeInterval(86400 - 0.001)
            if start <= end {
                items = items.filter { $0.transactionDate >= start && $0.transactionDate <= end }
            }
        }

        totalExpense = FinanceCalculationService.expenseNet(in: .distantPast...Date.distantFuture, transactions: items)
        totalIncome = FinanceCalculationService.incomeTotal(in: .distantPast...Date.distantFuture, transactions: items)

        // 当日收支汇总：始终读取真实数据库，按当前汇总日期所在自然日计算，并遵守统一财务口径
        // （退款冲减支出、转账/不计收支记录排除、待付款/失败记录排除）。
        let dayRange = FinanceCalculationService.dayRange(for: summaryDate, calendar: calendar)
        let daySummary = FinanceCalculationService.summary(
            transactions: all,
            categories: categories,
            in: dayRange,
            calendar: calendar
        )
        dayExpense = daySummary.totalExpense
        dayIncome = daySummary.totalIncome
        dayNet = daySummary.net
        dayTransactionCount = daySummary.transactionCount

        let sorted: [Transaction]
        switch sort {
        case .dateDesc: sorted = items.sorted { $0.transactionDate > $1.transactionDate }
        case .dateAsc: sorted = items.sorted { $0.transactionDate < $1.transactionDate }
        case .amountDesc: sorted = items.sorted { $0.amount > $1.amount }
        case .amountAsc: sorted = items.sorted { $0.amount < $1.amount }
        }

        if sort.isAmountBased {
            sections = sorted.isEmpty ? [] : [TransactionSection(id: "amount", title: "按金额排序", date: Date(), items: sorted)]
            return
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M月d日 EEEE"
        var grouped: [Date: [Transaction]] = [:]
        for tx in sorted {
            grouped[calendar.startOfDay(for: tx.transactionDate), default: []].append(tx)
        }
        let days = grouped.keys.sorted(by: sort == .dateDesc ? (>) : (<))
        sections = days.map { day in
            TransactionSection(id: ISO8601DateFormatter().string(from: day), title: df.string(from: day), date: day, items: grouped[day] ?? [])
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

    /// 前/后一天切换当日汇总（不影响账单筛选条件）。
    func stepSummaryDay(by delta: Int) {
        let calendar = Calendar.current
        summaryDate = calendar.startOfDay(for: calendar.date(byAdding: .day, value: delta, to: summaryDate) ?? summaryDate)
        refresh()
    }

    func goToTodaySummary() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        trackedToday = today
        summaryDate = today
        refresh()
    }

    /// 跨过午夜或从后台回到前台：若用户仍在看「今天」，自动切到新的今天；若在看历史日期则保持不动。
    func handleDayChanged() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if calendar.isDate(summaryDate, inSameDayAs: trackedToday) {
            summaryDate = today
        }
        trackedToday = today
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
        return categories.first { $0.id == id }?.name
    }

    func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}
