import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AutoSetupView: View {
    @ObservedObject var settings: SettingsViewModel
    @State private var showImagePicker = false
    @State private var userConfirmedSetup = false
    @State private var testResult: String?

    private var connected: Bool {
        PersistenceController.isAppGroupAvailable && userConfirmedSetup && settings.lastTestSucceeded
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(connected ? "已连接" : "待配置", systemImage: connected ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.headline)
                        .foregroundStyle(connected ? AppTheme.incomeGreen : AppTheme.secondaryText)
                    Text("双击背板 → 快捷指令截屏 → 本地 OCR → 自动入账。App 不监听背板动作。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    if !PersistenceController.isAppGroupAvailable {
                        Text("当前签名未启用 App Groups（group.com.energyledger.app），已降级为本地数据库：App 可正常使用，但后台自动记账无法与主 App 共享数据。需使用含 App Groups 的付费开发者签名。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.expenseRed)
                    }
                    if let date = UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.lastTestDate) as? Date {
                        Text("最近识别测试：\(DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short))")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("第一步：添加快捷指令") {
                Text("在 iPhone「快捷指令」App 中新建快捷指令，命名为「Energy 记账 - 双击背板自动记账」，依次添加：① 截屏 ② Energy 记账 · 识别付款截图，并将「截屏」输出传入「付款截图」参数。")
                    .font(.subheadline)
                Button("打开快捷指令 App") {
                    if let url = URL(string: "shortcuts://") {
                        UIApplication.shared.open(url)
                    }
                }
            }

            Section("第二步：绑定轻点背面") {
                Text("设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 → 选择「Energy 记账 - 双击背板自动记账」。")
                    .font(.subheadline)
                Button("打开系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }

            Section("第三步：完成测试") {
                Button {
                    showImagePicker = true
                } label: {
                    HStack {
                        Label("测试自动记账（选择一张付款截图）", systemImage: "doc.text.viewfinder")
                        Spacer()
                        if settings.isTesting { ProgressView() }
                    }
                }
                .disabled(settings.isTesting)

                Text("此按钮会真实执行 Vision OCR 与数据库保存逻辑；不使用模拟数据。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)

                if let testResult {
                    Text(testResult)
                        .font(.subheadline)
                        .foregroundStyle(settings.lastTestSucceeded ? AppTheme.incomeGreen : AppTheme.expenseRed)
                }

                Toggle("我已按前两步完成快捷指令与轻点背面配置", isOn: $userConfirmedSetup)
                Text("系统未向第三方 App 开放快捷指令安装状态的查询接口，因此此处只依据你的确认与实际测试结果显示“已连接”，不伪造安装成功状态。")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("排查提示") {
                Text("若双击背板无反应：确认「轻点两下」已绑定该快捷指令；若运行后出现系统确认提示，请记录 iOS 版本并按 Docs/iOS系统限制说明.md 中的兼容方案处理。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .navigationTitle("自动记账设置")
        .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        let summary = await settings.testRecognition(imageData: data)
                        testResult = summary
                    } else {
                        testResult = "无法读取所选图片"
                    }
                }
            case .failure(let error):
                testResult = "未选择图片：\(error.localizedDescription)"
            }
        }
    }
}
