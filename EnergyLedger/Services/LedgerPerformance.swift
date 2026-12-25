import Foundation
import os

/// 性能埋点（OSSignposter）：在 Instruments 的 Points of Interest 中可直接看到
/// 账单首屏加载、缓存命中刷新、历史分页、缓存重建等区间耗时。
enum LedgerPerformance {
    static let signposter = OSSignposter(subsystem: "com.energyledger.app", category: "Performance")

    enum Interval {
        case transactionInitial
        case transactionRefresh
        case transactionPage
        case cacheReload
        case campusOCR
        case campusIngest

        var name: StaticString {
            switch self {
            case .transactionInitial: return "TransactionsInitialLoad"
            case .transactionRefresh: return "TransactionsRefresh"
            case .transactionPage: return "TransactionsLoadHistoryPage"
            case .cacheReload: return "LedgerCacheReload"
            case .campusOCR: return "CampusCardOCR"
            case .campusIngest: return "CampusCardIngest"
            }
        }
    }

    static func begin(_ interval: Interval) -> OSSignpostIntervalState {
        signposter.beginInterval(interval.name)
    }

    static func end(_ interval: Interval, _ state: OSSignpostIntervalState) {
        signposter.endInterval(interval.name, state)
    }

    static func event(_ message: String) {
        signposter.emitEvent("\(message, privacy: .public)")
    }
}
