import SwiftUI
import SwiftData

struct PrivacySettingsView: View {
    @ObservedObject var settings: SettingsViewModel
    @State private var showDeleteConfirm = false

    var body: some View {
        List {
            Section("应用锁") {
                Toggle("Face ID / 设备密码解锁", isOn: Binding(
                    get: { SecurityService.isAppLockEnabled },
                    set: { SecurityService.setAppLockEnabled($0) }
                ))
                Text("进入后台或重新启动后需要验证；验证凭据与加密密钥仅存于本机钥匙串。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("本地数据保护") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本地优先架构")
                        .font(.subheadline.weight(.medium))
                    Text("OCR 与分类完全在本机进行，默认不联网、不上传截图；成功入账后不保留原始截图；待处理截图以 AES-256-GCM 加密保存。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section("数据备份") {
                NavigationLink {
                    BackupRestoreView(settings: settings)
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                }
                Text("当前共 \(settings.transactionCount) 笔账单。卸载应用前请先将完整备份保存到「文件」App 或 iCloud Drive。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section {
                Button("删除全部本地数据", role: .destructive) {
                    showDeleteConfirm = true
                }
            }
        }
        .navigationTitle("隐私与安全")
        .alert("确认删除全部账单？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                settings.deleteAllData()
            }
        } message: {
            Text("将清空全部账单、待处理队列与预算，且不可恢复。建议先导出备份。")
        }
    }
}
