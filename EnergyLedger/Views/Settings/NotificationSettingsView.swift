import SwiftUI

struct NotificationSettingsView: View {
    var body: some View {
        List {
            Section("自动记账") {
                Toggle("记账成功轻提示", isOn: toggle(for: AppConfiguration.DefaultsKey.successNotificationEnabled))
                Text("默认关闭。开启后仅显示一条轻量通知，不要求确认。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Section("预算与汇总") {
                Toggle("预算超支提醒", isOn: toggle(for: AppConfiguration.DefaultsKey.budgetAlertEnabled))
                Toggle("每日消费汇总（21:00）", isOn: toggle(for: AppConfiguration.DefaultsKey.dailySummaryEnabled))
                Toggle("月度消费报告（每月 1 日 09:00）", isOn: toggle(for: AppConfiguration.DefaultsKey.monthlyReportEnabled))
            }
            Section {
                Button("立即请求通知权限") {
                    Task { _ = await NotificationService.syncScheduledReminders() }
                }
            }
        }
        .navigationTitle("提醒")
        .task {
            _ = await NotificationService.syncScheduledReminders()
        }
    }

    private func toggle(for key: String) -> Binding<Bool> {
        Binding(
            get: { UserDefaults.standard.bool(forKey: key) },
            set: { value in
                UserDefaults.standard.set(value, forKey: key)
                Task { _ = await NotificationService.syncScheduledReminders() }
            }
        )
    }
}
