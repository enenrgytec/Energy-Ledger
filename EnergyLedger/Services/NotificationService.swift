import Foundation
import UserNotifications

enum NotificationService {
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    /// 轻量、默认关闭的成功通知；不弹出识别结果页，不要求确认。
    static func postAutoBookSuccess(amount: Decimal, merchant: String, category: String?) {
        guard UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.successNotificationEnabled) else { return }
        let content = UNMutableNotificationContent()
        content.title = "已自动记账"
        content.body = "\(merchant) \(MoneyFormatter.string(amount))\(category.map { " · " + $0 } ?? "")"
        content.sound = nil
        content.badge = nil
        let request = UNNotificationRequest(
            identifier: "\(AppConfiguration.NotificationID.success).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func postPendingReminder(count: Int) {
        guard count > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "有 \(count) 笔账单待处理"
        content.body = "打开 Energy 记账核对后即可入账"
        let request = UNNotificationRequest(
            identifier: "\(AppConfiguration.NotificationID.success).pending",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func postBudgetAlert(name: String, used: Decimal, limit: Decimal) {
        guard UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled) else { return }
        let content = UNMutableNotificationContent()
        content.title = "预算提醒 · \(name)"
        content.body = "已使用 \(MoneyFormatter.string(used)) / \(MoneyFormatter.string(limit))"
        let request = UNNotificationRequest(
            identifier: "\(AppConfiguration.NotificationID.budget).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func syncScheduledReminders() async {
        let center = UNUserNotificationCenter.current()
        let ids = [
            AppConfiguration.NotificationID.dailySummary,
            AppConfiguration.NotificationID.monthlyReport
        ]
        center.removePendingNotificationRequests(withIdentifiers: ids)

        let granted = await requestAuthorization()
        guard granted else { return }

        if UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.dailySummaryEnabled) {
            var comps = DateComponents()
            comps.hour = 21
            comps.minute = 0
            let content = UNMutableNotificationContent()
            content.title = "今日消费汇总"
            content.body = "打开 Energy 记账查看今日支出与待处理账单"
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: AppConfiguration.NotificationID.dailySummary, content: content, trigger: trigger), withCompletionHandler: nil)
        }

        if UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled) {
            var comps = DateComponents()
            comps.day = 1
            comps.hour = 9
            comps.minute = 0
            let content = UNMutableNotificationContent()
            content.title = "月度消费报告"
            content.body = "上月分类统计已生成，打开 Energy 记账查看"
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: AppConfiguration.NotificationID.monthlyReport, content: content, trigger: trigger), withCompletionHandler: nil)
        }
    }
}
