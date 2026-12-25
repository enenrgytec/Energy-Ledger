import Foundation

/// 全局常量与运行阈值。所有金额计算使用 Decimal；Double 仅用于置信度与图表坐标。
enum AppConfiguration {
    static let appName = "Energy 记账"
    static let englishName = "Energy Ledger"
    static let storeName = "EnergyLedger"
    static let defaultCurrency = "CNY"

    /// 去重时间窗口（秒）：同一平台、同一金额、同一商户、同一类型在该窗口内视为重复截图。
    static let duplicateTimeWindow: TimeInterval = 90

    /// 自动入账硬门槛（与 OCR 平均置信度无关，逐字段评分）
    static let minimumAmountScore: Double = 0.70
    static let minimumStatusScore: Double = 0.80
    static let minimumMerchantScore: Double = 0.60
    static let minimumDateScore: Double = 0.55
    static let minimumOverallConfidence: Double = 0.72

    /// 用户默认开关（UserDefaults 键）
    enum DefaultsKey {
        static let autoBookEnabled = "auto_book_enabled"
        static let successNotificationEnabled = "success_notification_enabled"
        static let budgetAlertEnabled = "budget_alert_enabled"
        static let dailySummaryEnabled = "daily_summary_enabled"
        static let monthlyReportEnabled = "monthly_report_enabled"
        static let currency = "default_currency"
        static let setupCompleted = "setup_completed"
        static let setupGuideShown = "setup_guide_shown"
        static let lastTestSucceeded = "last_manual_test_succeeded"
        static let lastTestDate = "last_manual_test_date"
        static let defaultMonthlyBudget = "default_monthly_budget"
        static let budgetWarningThreshold = "budget_warning_threshold"
        static let appearance = "appearance_mode"
    }

    /// 通知标识符
    enum NotificationID {
        static let success = "energyledger.auto.success"
        static let budget = "energyledger.budget.alert"
        static let dailySummary = "energyledger.daily.summary"
        static let monthlyReport = "energyledger.monthly.report"
    }
}

extension Notification.Name {
    /// 账单数据发生写入/删除/修改后广播，首页、账单、统计、预算同步刷新。
    static let ledgerTransactionsDidChange = Notification.Name("energyledger.transactions.didChange")
}
