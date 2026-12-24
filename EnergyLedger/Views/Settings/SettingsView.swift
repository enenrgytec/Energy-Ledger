import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsViewModel

    var body: some View {
        NavigationStack {
            List {
                Section("自动记账") {
                    NavigationLink {
                        AutoSetupView(settings: settings)
                    } label: {
                        Label("快捷指令配置", systemImage: "bolt.horizontal.circle")
                    }
                    Toggle("自动记账", isOn: Binding(
                        get: { UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool ?? true },
                        set: { UserDefaults.standard.set($0, forKey: AppConfiguration.DefaultsKey.autoBookEnabled) }
                    ))
                    NavigationLink {
                        PendingQueueView(settings: settings)
                    } label: {
                        Label("待处理账单", systemImage: "tray.and.arrow.down")
                            .badge(settings.pendingCount)
                    }
                }

                Section("账单管理") {
                    Picker("默认货币", selection: Binding(
                        get: { UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.currency) ?? "CNY" },
                        set: { UserDefaults.standard.set($0, forKey: AppConfiguration.DefaultsKey.currency) }
                    )) {
                        Text("人民币 ¥ (CNY)").tag("CNY")
                        Text("美元 $ (USD)").tag("USD")
                        Text("欧元 € (EUR)").tag("EUR")
                        Text("港币 HK$ (HKD)").tag("HKD")
                        Text("日元 ¥ (JPY)").tag("JPY")
                    }
                    NavigationLink {
                        CategorySettingsView()
                    } label: {
                        Label("消费分类与关键词", systemImage: "tag")
                    }
                    NavigationLink {
                        DataTransferView(settings: settings)
                    } label: {
                        Label("导入 / 导出账单", systemImage: "arrow.left.arrow.right")
                    }
                }

                Section("提醒") {
                    NavigationLink {
                        NotificationSettingsView()
                    } label: {
                        Label("预算与消费提醒", systemImage: "bell")
                    }
                }

                Section("隐私与安全") {
                    NavigationLink {
                        PrivacySettingsView(settings: settings)
                    } label: {
                        Label("Face ID、本地保护与数据", systemImage: "lock.shield")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppConfiguration.appName + " · " + AppConfiguration.englishName)
                            .font(.footnote.weight(.medium))
                        Text("本地 OCR · 默认不联网 · 不上传截图")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
            }
            .navigationTitle("设置")
            .onAppear { settings.refresh() }
        }
    }
}
