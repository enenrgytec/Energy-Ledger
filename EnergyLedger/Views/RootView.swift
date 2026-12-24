import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = SettingsViewModel()
    @State private var locked = false
    @State private var selection = RootTab.home.rawValue
    @State private var showSetupGuide = false
    @AppStorage(AppConfiguration.DefaultsKey.appearance) private var appearance = "system"

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        // 原生 TabView：iOS 26 自动采用系统 Liquid Glass 底栏，
        // 自带正确命中测试、安全区与滚动行为，不再使用悬浮覆盖层。
        TabView(selection: $selection) {
            DashboardView(settings: settings, onOpenBudget: { selection = RootTab.budget.rawValue })
                .tabItem { Label(RootTab.home.title, systemImage: RootTab.home.icon) }
                .tag(RootTab.home.rawValue)

            TransactionsView()
                .tabItem { Label(RootTab.bills.title, systemImage: RootTab.bills.icon) }
                .tag(RootTab.bills.rawValue)

            StatisticsView()
                .tabItem { Label(RootTab.statistics.title, systemImage: RootTab.statistics.icon) }
                .tag(RootTab.statistics.rawValue)

            BudgetView()
                .tabItem { Label(RootTab.budget.title, systemImage: RootTab.budget.icon) }
                .tag(RootTab.budget.rawValue)
        }
        .tint(AppTheme.energyBlue)
        .preferredColorScheme(preferredScheme)
        .fullScreenCover(isPresented: $locked) {
            AppLockView {
                locked = false
            }
        }
        .sheet(isPresented: $showSetupGuide) {
            NavigationStack {
                AutoSetupView(settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                UserDefaults.standard.set(true, forKey: AppConfiguration.DefaultsKey.setupGuideShown)
                                showSetupGuide = false
                            }
                        }
                    }
            }
        }
        .onAppear {
            settings.bind(context)
            if SecurityService.isAppLockEnabled {
                locked = true
            } else if !UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.setupGuideShown) {
                showSetupGuide = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && SecurityService.isAppLockEnabled {
                locked = true
            }
        }
    }
}

private enum RootTab: Int, CaseIterable, Identifiable {
    case home = 0
    case bills = 1
    case statistics = 2
    case budget = 3

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .home: return "首页"
        case .bills: return "账单"
        case .statistics: return "统计"
        case .budget: return "预算"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .bills: return "list.bullet.rectangle"
        case .statistics: return "chart.bar.xaxis"
        case .budget: return "gauge.with.dots.needle.50percent"
        }
    }
}

private struct AppLockView: View {
    let onUnlock: () -> Void
    @State private var message = "请验证 Face ID / 设备密码以解锁账单"

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(AppTheme.energyBlue)
            Text("Energy 记账已锁定")
                .font(.title2.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
            Button("解锁") {
                Task {
                    let ok = await SecurityService.unlockWithBiometrics()
                    if ok {
                        onUnlock()
                    } else {
                        message = "验证未通过，请重试"
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.energyBlue)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.appBackground.ignoresSafeArea())
        .task {
            let ok = await SecurityService.unlockWithBiometrics()
            if ok { onUnlock() }
        }
    }
}
