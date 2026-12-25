import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 系统文档选择器（UIKit `UIDocumentPickerViewController`）。
///
/// 为什么不用 SwiftUI `.fileImporter`：
/// - `.fileImporter` 底层以 `asCopy: false` 打开文件，依赖 File Provider 的“原地开放”能力；
///   当文件在 iCloud Drive 尚未下载、来自微信/QQ/钉钉等第三方提供商、或提供者只支持导入副本时，
///   会出现“文件可见、不是灰色，但点击选不中 / 选完读不到”的情况；
/// - 这里改用 `UIDocumentPickerViewController(forOpeningContentTypes:asCopy: true)`：由系统把文件
///   复制到 App 的临时目录，选择与读取都不再依赖外部提供者的原地访问权限。
///
/// 允许的类型统一为 `.json` / `.energyBackup` / `.zip` / `.data`（public.data 覆盖所有数据文件，
/// 扩展名不标准或 UTI 未注册的旧备份也能选中）。文件真实格式不靠扩展名判断，
/// 而是选完后由 `BackupService.parse` 按内容（ZIP 魔数 / JSON 文本）识别并严格校验。
struct BackupDocumentPickerHost: UIViewControllerRepresentable {
    let isPresented: Bool
    let allowedContentTypes: [UTType]
    let onPick: (Result<URL, Error>) -> Void
    let onDismiss: () -> Void

    static let defaultAllowedContentTypes: [UTType] = [.energyBackup, .json, .zip, .data]

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> HostController {
        let controller = HostController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: HostController, context: Context) {
        context.coordinator.parent = self
        guard isPresented else { return }
        guard !context.coordinator.isPresenting else { return }
        context.coordinator.isPresenting = true
        DispatchQueue.main.async { [weak coordinator = context.coordinator, weak controller] in
            guard let coordinator, let controller else { return }
            coordinator.present(from: controller)
        }
    }

    final class HostController: UIViewController {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: BackupDocumentPickerHost
        var isPresenting = false

        init(_ parent: BackupDocumentPickerHost) {
            self.parent = parent
        }

        func present(from host: UIViewController) {
            guard host.view.window != nil, host.presentedViewController == nil else {
                // 视图尚未挂到窗口（极短的过渡帧）：下一轮重试一次，仍失败则复位状态
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak host] in
                    guard let self else { return }
                    guard let host, host.view.window != nil, host.presentedViewController == nil else {
                        self.isPresenting = false
                        self.parent.onDismiss()
                        return
                    }
                    self.presentPicker(from: host)
                }
                return
            }
            presentPicker(from: host)
        }

        private func presentPicker(from host: UIViewController) {
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: parent.allowedContentTypes,
                asCopy: true
            )
            picker.delegate = self
            picker.allowsMultipleSelection = false
            picker.shouldShowFileExtensions = true
            if let directory = Self.uiTestInitialDirectory() {
                picker.directoryURL = directory
            }
            host.present(picker, animated: true)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            isPresenting = false
            let picked = urls.first
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.onDismiss()
                if let picked {
                    self.parent.onPick(.success(picked))
                } else {
                    self.parent.onPick(.failure(BackupError.unreadableFile("系统文件选择器未返回文件地址")))
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            isPresenting = false
            DispatchQueue.main.async { [weak self] in
                self?.parent.onDismiss()
            }
        }

        /// 仅用于模拟器上的 XCUITest：让选择器直接打开 App 的 Documents 目录（由测试流程预先放入真实旧版 JSON）。
        /// 正常运行时返回 nil，选择器从系统默认位置（最近项目 / 浏览）开始。
        private static func uiTestInitialDirectory() -> URL? {
            let env = ProcessInfo.processInfo.environment
            guard env["ENERGYLEDGER_UITEST_IMPORT_DIRECTORY"] == "1" else { return nil }
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        }
    }
}
