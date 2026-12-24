import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = SettingsViewModel()
    @State private var locked = false
    @State private var selection = 0
    @State private var showSetupGuide = false

    var body: some View {
        ZStack(alignment: .bottom) {
            tabContent
            liquidGlassTabBar
        }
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

    @ViewBuilder
    private var tabContent: some View {
        Group {
            switch selection {
            case 0: DashboardView(settings: settings)
            case 1: TransactionsView()
            case 2: StatisticsView()
            case 3: BudgetView()
            default: DashboardView(settings: settings)
            }
        }
        .padding(.bottom, 100)
    }

    /// 悬浮液态玻璃底栏：iOS 26 原生 glassEffect，iOS 17–25 用 ultraThinMaterial + 镜面高光兼容。
    @ViewBuilder
    private var liquidGlassTabBar: some View {
        let bar = HStack(spacing: 4) {
            ForEach(RootTab.allCases) { tab in
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                        selection = tab.rawValue
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 20, weight: selection == tab.rawValue ? .semibold : .regular))
                            .symbolEffect(.bounce, value: selection == tab.rawValue)
                        Text(tab.title)
                            .font(.system(size: 10, weight: selection == tab.rawValue ? .semibold : .regular))
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(selection == tab.rawValue ? AppTheme.energyBlue : AppTheme.secondaryText)
                    .background {
                        if selection == tab.rawValue {
                            selectedPill
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .scaleEffect(selection == tab.rawValue ? 1.02 : 1.0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab.rawValue ? .isSelected : [])
            }
        }
        .padding(6)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            bar.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: 28, style: .continuous)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        } else {
            legacyBar(bar)
        }
        #else
        legacyBar(bar)
        #endif
    }

    /// 选中态光泽胶囊：叠在液态玻璃底栏之上，带镜面高光与弹簧缩放。
    private var selectedPill: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(AppTheme.energyBlue.opacity(0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.08)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.7
                    )
            )
    }

    @ViewBuilder
    private func legacyBar<V: View>(_ content: V) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
            .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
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
