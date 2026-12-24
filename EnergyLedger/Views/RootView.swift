import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = SettingsViewModel()
    @State private var locked = false
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            DashboardView(settings: settings)
                .tabItem { Label("首页", systemImage: "house") }
                .tag(0)
            TransactionsView()
                .tabItem { Label("账单", systemImage: "list.bullet.rectangle") }
                .tag(1)
            StatisticsView()
                .tabItem { Label("统计", systemImage: "chart.bar.xaxis") }
                .tag(2)
            BudgetView()
                .tabItem { Label("预算", systemImage: "gauge.with.dots.needle.50percent") }
                .tag(3)
        }
        .tint(AppTheme.energyBlue)
        .fullScreenCover(isPresented: $locked) {
            AppLockView {
                locked = false
            }
        }
        .onAppear {
            settings.bind(context)
            if SecurityService.isAppLockEnabled { locked = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && SecurityService.isAppLockEnabled {
                locked = true
            }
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
