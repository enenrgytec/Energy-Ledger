import Foundation
import os

/// 性能埋点（OSSignposter）：在 Instruments 的 Points of Interest 中可直接看到
/// 账单首屏加载、缓存命中刷新、历史分页、缓存重建等区间耗时。
enum LedgerPerformance {
    static let signposter = OSSignposter(subsystem: "com.energyledger.app", category: "Performance")

    enum Interval: StaticString {
        case transactionInitial = "TransactionsInitialLoad"
        case transactionRefresh = "TransactionsRefresh"
        case transactionPage = "TransactionsLoadHistoryPage"
        case cacheReload = "LedgerCacheReload"
        case campusOCR = "CampusCardOCR"
        case campusIngest = "CampusCardIngest"
    }

    static func begin(_ interval: Interval) -> OSSignpostIntervalState {
        signposter.beginInterval(interval.rawValue)
    }

    static func end(_ interval: Interval, _ state: OSSignpostIntervalState) {
        signposter.endInterval(interval.rawValue, state)
    }

    static func event(_ message: String) {
        signposter.emitEvent("\(message, privacy: .public)")
    }
}
