import SwiftUI
import SwiftData
import PhotosUI
import UIKit

enum PhotoBookkeepingMode: String, Identifiable {
    case camera
    case album
    var id: String { rawValue }
    var title: String { self == .camera ? "拍照记账" : "相册导入" }
}

/// 拍照 / 相册自动识别记账：逐张 OCR → 统一解析 → 金额有效直接入账，显示进度与每张结果。
struct PhotoBookkeepingView: View {
    let mode: PhotoBookkeepingMode
    var onSaved: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var isProcessing = false
    @State private var progressText = ""
    @State private var results: [String] = []
    @State private var savedCount = 0

    init(mode: PhotoBookkeepingMode, onSaved: @escaping () -> Void = {}) {
        self.mode = mode
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(mode == .camera ? "拍摄付款凭证 / 小票" : "选择账单截图或付款凭证", systemImage: mode == .camera ? "camera.viewfinder" : "photo.on.rectangle.angled")
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                        Text("支持微信支付、支付宝、美团外卖、淘宝闪购、淘宝、京东、银行凭证与普通消费小票。识别到有效金额即自动入账，多张图片逐张处理。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(cornerRadius: AppTheme.compactRadius)

                    if mode == .camera {
                        Button {
                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                showCamera = true
                            } else {
                                results.append("当前设备不支持拍照，请改用「相册导入」")
                            }
                        } label: {
                            Label("打开相机拍照", systemImage: "camera.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.energyBlue)
                        .disabled(isProcessing)
                    } else {
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: 10, matching: .images) {
                            Label("从相册选择图片（最多 10 张）", systemImage: "photo.on.rectangle")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.energyBlue)
                        .disabled(isProcessing)
                        .onChange(of: pickerItems) { _, newItems in
                            guard !newItems.isEmpty else { return }
                            Task { await processPickerItems(newItems) }
                        }
                    }

                    if isProcessing || !progressText.isEmpty {
                        HStack(spacing: 10) {
                            if isProcessing { ProgressView().tint(AppTheme.energyBlue) }
                            Text(progressText.isEmpty ? "处理中…" : progressText)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.primaryText)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassSurface(cornerRadius: 14)
                    }

                    if !results.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("识别结果").font(.headline).foregroundStyle(AppTheme.primaryText)
                            ForEach(Array(results.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.primaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(14)
                        .glassSurface(cornerRadius: AppTheme.compactRadius)
                    }

                    if savedCount > 0 {
                        Button("完成") { onSaved(); dismiss() }
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.energyBlue)
                            .frame(maxWidth: .infinity)
                    }

                    Text("图片仅在本机识别，不上传，也不会长期保存原图。重复图片会按「图片哈希 + 交易信息」自动跳过。")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(AppTheme.pagePadding)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { onSaved(); dismiss() }
                }
            }
            .sheet(isPresented: $showCamera) {
                CameraImagePicker { data in
                    Task { await process(data: data, label: "拍照") }
                }
                .ignoresSafeArea()
            }
        }
    }

    @MainActor
    private func processPickerItems(_ items: [PhotosPickerItem]) async {
        isProcessing = true
        results = []
        progressText = "准备处理 \(items.count) 张图片…"
        for (index, item) in items.enumerated() {
            progressText = "正在识别第 \(index + 1)/\(items.count) 张…"
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    await process(data: data, label: "第 \(index + 1) 张")
                } else {
                    results.append("第 \(index + 1) 张：无法读取图片")
                }
            } catch {
                results.append("第 \(index + 1) 张：读取失败 \(error.localizedDescription)")
            }
        }
        progressText = "已处理 \(items.count) 张，成功入账 \(savedCount) 笔"
        isProcessing = false
        pickerItems = []
    }

    @MainActor
    private func process(data: Data, label: String) async {
        do {
            let outcome = try await ImageTransactionRecognitionService.recognizeAndSave(imageData: data, context: context)
            if outcome.draft.amount == nil {
                results.append("\(label)：未识别到有效金额，未生成账单")
                progressText = "正在识别…"
                return
            }
            let summary: String
            switch outcome.outcome {
            case .posted(let tx):
                savedCount += 1
                summary = "已入账 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
            case .needsReview(let tx):
                savedCount += 1
                summary = "已保存待核实 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
            case .duplicate(_, let reason):
                summary = "重复已跳过（\(reason.rawValue)）"
            case .ignored(let reason):
                summary = "未入账：\(reason)"
            }
            results.append("\(label)：\(summary)")
            progressText = "已处理 \(results.count) 张，成功入账 \(savedCount) 笔"
            onSaved()
        } catch {
            results.append("\(label)：识别失败 \(error.localizedDescription)")
            progressText = "识别出错"
        }
    }
}

/// 系统相机拍照（UIImagePickerController，无需额外采集会话管理）。
struct CameraImagePicker: UIViewControllerRepresentable {
    let onImageData: (Data) -> Void

    init(onImageData: @escaping (Data) -> Void) {
        self.onImageData = onImageData
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraImagePicker

        init(_ parent: CameraImagePicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.85) {
                parent.onImageData(data)
            }
            picker.dismiss(animated: true)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}
