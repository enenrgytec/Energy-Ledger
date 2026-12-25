import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsViewModel
    @AppStorage(AppConfiguration.DefaultsKey.autoBookEnabled) private var autoBookEnabled = true

    var body: some View {
        NavigationStack {
            List {
                Section("自动记账") {
                    NavigationLink {
                        AutoSetupView(settings: settings)
                    } label: {
                        Label("快捷指令与 OCR 测试", systemImage: "bolt.horizontal.circle")
                    }
                    // 2.2：识别到有效金额即直接入账，不受此开关限制；开关仅控制入账成功通知。
                    Toggle("入账成功后发送通知", isOn: $autoBookEnabled)
                    NavigationLink {
                        ReviewCenterView(settings: settings)
                    } label: {
                        Label("待核实账单", systemImage: "exclamationmark.triangle")
                            .badge(settings.pendingCount)
                    }
                }

                Section("账单管理") {
                    NavigationLink {
                        CategorySettingsView()
                    } label: {
                        Label("分类与关键词", systemImage: "tag")
                    }
                    NavigationLink {
                        MerchantRulesView()
                    } label: {
                        Label("商户规则与学习记录", systemImage: "building.2")
                    }
                    NavigationLink {
                        ExcelImportView()
                    } label: {
                        Label("导入 Excel 账单", systemImage: "tablecells")
                    }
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
                }

                Section("预算管理") {
                    NavigationLink {
                        BudgetPreferencesView()
                    } label: {
                        Label("默认月预算与提醒阈值", systemImage: "gauge.with.dots.needle.50percent")
                    }
                    NavigationLink {
                        NotificationSettingsView()
                    } label: {
                        Label("预算与消费提醒", systemImage: "bell")
                    }
                }

                Section("数据管理") {
                    NavigationLink {
                        BackupRestoreView(settings: settings)
                    } label: {
                        Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                    }
                    NavigationLink {
                        DataTransferView(settings: settings)
                    } label: {
                        Label("导入 Excel / CSV 与导入记录", systemImage: "arrow.left.arrow.right")
                    }
                }

                Section("隐私与安全") {
                    NavigationLink {
                        PrivacySettingsView(settings: settings)
                    } label: {
                        Label("Face ID、本地保护与数据清理", systemImage: "lock.shield")
                    }
                }

                Section("外观") {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        Label("浅色 / 深色 / 跟随系统", systemImage: "circle.lefthalf.filled")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppConfiguration.appName + " 2.0 · " + AppConfiguration.englishName)
                            .font(.footnote.weight(.medium))
                        Text("本地 OCR · 本地数据库 · 截图不上传 · 无需 App Groups")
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
