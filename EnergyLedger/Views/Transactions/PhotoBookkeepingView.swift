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
    /// 识别目标：默认自动识别（普通支付截图 / 外卖订单 / 校园卡流水 / 消费小票），也可手动指定校园卡流水识别
    @State private var target: PhotoRecognitionTarget = .auto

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
                        Text("支持微信支付、支付宝、美团外卖、淘宝闪购、淘宝、京东、银行凭证、普通消费小票，以及校园卡流水截图批量识别。识别到有效金额即自动入账，多张图片逐张处理。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(cornerRadius: AppTheme.compactRadius)

                    recognitionTargetCard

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

    /// 识别类型选择：自动识别 + 手动指定（校园卡流水识别 / 普通支付截图 / 外卖订单 / 普通消费小票）。
    private var recognitionTargetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("识别类型")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
            // 自适应换行：五种识别类型必须在卡片内全部可见，不再用横向滚动把最后一个入口藏在屏幕外。
            FlowChipsLayout(spacing: 8, lineSpacing: 8) {
                ForEach(PhotoRecognitionTarget.allCases) { option in
                    Button {
                        target = option
                    } label: {
                        Text(option.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(target == option ? Color.white : AppTheme.energyBlue)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                target == option ? AppTheme.energyBlue : AppTheme.energyBlueSoft,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(target == option ? AccessibilityTraits.isSelected : [])
                }
            }
            .padding(.vertical, 1)
            Text(targetHint)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var targetHint: String {
        switch target {
        case .auto: return "自动判断图片类型：校园卡流水会按「日期 + 时间 + 金额 + 商户 + 余额」逐笔拆分并批量入账；其余走支付账单解析。"
        case .campusCard: return "校园卡流水识别：一张截图可包含多笔交易，按行拆分后逐笔保存；右侧「余额」不会被当成消费金额，商户末尾窗口号（如 15）会保留。"
        case .paymentScreenshot: return "普通支付截图：微信 / 支付宝等付款成功页。"
        case .takeaway: return "外卖订单：美团外卖 / 饿了么订单详情。"
        case .receipt: return "普通消费小票：超市 / 餐饮收银小票。"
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
            let lines = try await OCRService.recognize(imageData: data)
            let kind = target.forcedContentKind ?? PhotoImportKindDetector.detect(lines: lines)
            if kind == .campusCard {
                try await processCampusCard(lines: lines, imageData: data, label: label)
                return
            }
            let outcome = try ImageTransactionRecognitionService.recognizeAndSave(
                lines: lines, imageData: data, now: Date(), context: context
            )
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
                summary = "已保存待补充 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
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

    /// 校园卡流水：一张截图可拆分出多笔交易，识别出的有效记录直接批量保存，不要求逐笔确认。
    @MainActor
    private func processCampusCard(lines: [OCRLine], imageData: Data, label: String) async throws {
        let now = Date()
        let result = try CampusCardOCRService.recognize(lines: lines, now: now, calendar: .current)
        guard !result.records.isEmpty else {
            results.append("\(label)：未识别到校园卡流水（需要包含日期、时间、交易金额与余额）")
            progressText = "正在识别…"
            return
        }
        let state = LedgerPerformance.begin(.campusIngest)
        defer { LedgerPerformance.end(.campusIngest, state) }
        let imageHash = ScreenshotProcessor.sha256Hex(of: imageData) ?? UUID().uuidString
        let drafts = result.drafts(imageHash: imageHash)
        let outcomes = try TransactionIngestionService.ingest(drafts, now: now, context: context)

        let postedCount = outcomes.filter { outcome in
            if case .posted = outcome { return true }
            return false
        }.count
        let skippedCount = outcomes.filter { outcome in
            if case .duplicate = outcome { return true }
            return false
        }.count
        savedCount += postedCount

        let calendar = Calendar.current
        let byDay = Dictionary(grouping: result.records.filter { $0.type == .expense }) { record in
            calendar.startOfDay(for: record.transactionDate)
        }
        let dayText = byDay.keys.sorted(by: >).map { day -> String in
            let total = (byDay[day] ?? []).reduce(Decimal(0)) { $0 + $1.amount }
            return "\(LedgerFormatters.monthDay.string(from: day)) \(MoneyFormatter.string(total))"
        }.joined(separator: " / ")
        let header = "\(label)：识别 \(result.records.count) 笔校园卡交易，已入账 \(postedCount) 笔"
            + (skippedCount > 0 ? "（\(skippedCount) 笔重复已跳过）" : "")
            + "；支出合计 \(MoneyFormatter.string(result.totalExpense))"
            + (dayText.isEmpty ? "" : "（\(dayText)）")
        results.append(header)
        for record in result.records {
            let sign = record.type == .expense ? "-" : "+"
            let balance = record.balance.map { " · 余额 \(MoneyFormatter.string($0))" } ?? ""
            results.append("  · \(LedgerFormatters.shortDateTime.string(from: record.transactionDate)) \(record.merchant) \(sign)\(MoneyFormatter.string(record.amount))\(balance)")
        }
        progressText = "已处理 \(results.count) 项，成功入账 \(savedCount) 笔"
        onSaved()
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

/// 自适应换行的胶囊布局：宽度不够时把后续入口换到下一行，保证全部识别类型都在卡片内可见。
private struct FlowChipsLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
