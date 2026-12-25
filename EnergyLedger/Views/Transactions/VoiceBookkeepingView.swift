import SwiftUI
import SwiftData

/// 语音记账：系统语音识别中文普通话 → 语音解析 → 统一入账，金额识别成功直接保存。
struct VoiceBookkeepingView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @StateObject private var speech = VoiceRecognitionService()
    @State private var pulse = false
    @State private var statusMessage: String?
    @State private var savedCount = 0
    @State private var didSave = false

    var onSaved: () -> Void = {}

    init(onSaved: @escaping () -> Void = {}) {
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer(minLength: 10)
                Text(didSave ? "已自动入账 \(savedCount) 笔" : (speech.isRecording ? "正在聆听…" : "语音记账"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text("试试说：「今天中午吃饭花了28块5」「昨天打车花了18元」「今天收到生活费1000元」")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                ZStack {
                    Circle()
                        .fill(AppTheme.energyBlue.opacity(speech.isRecording ? 0.18 : 0.08))
                        .frame(width: 150, height: 150)
                        .scaleEffect(pulse && speech.isRecording ? 1.18 : 1.0)
                        .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulse)
                    Circle()
                        .fill(AppTheme.energyBlue.opacity(0.22))
                        .frame(width: 112, height: 112)
                    Image(systemName: didSave ? "checkmark.circle.fill" : "mic.fill")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(didSave ? AppTheme.incomeGreen : AppTheme.energyBlue)
                }
                .onAppear { pulse = true }

                VStack(alignment: .leading, spacing: 8) {
                    Text("识别文字").font(.caption.weight(.medium)).foregroundStyle(AppTheme.secondaryText)
                    Text(speech.transcript.isEmpty ? "请开始说话…" : speech.transcript)
                        .font(.body)
                        .foregroundStyle(speech.transcript.isEmpty ? AppTheme.secondaryText : AppTheme.primaryText)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                        .padding(12)
                        .background(AppTheme.cardBackground.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.horizontal, AppTheme.pagePadding)

                if let message = statusMessage ?? speech.errorMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(speech.errorMessage != nil ? AppTheme.expenseRed : .orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Spacer()

                HStack(spacing: 12) {
                    Button {
                        speech.cancel()
                        dismiss()
                    } label: {
                        Text("取消")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.bordered)
                    .tint(AppTheme.secondaryText)
                    .disabled(didSave)

                    Button {
                        if speech.isRecording {
                            statusMessage = "正在识别并保存…"
                            speech.stop()
                        } else if !didSave {
                            statusMessage = nil
                            speech.start()
                        }
                    } label: {
                        Text(speech.isRecording ? "结束并保存" : "开始说话")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.energyBlue)
                    .disabled(didSave)
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 18)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("语音记账")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                speech.onFinish = { text in handleFinish(text) }
                speech.start()
            }
            .onDisappear { speech.cancel() }
        }
    }

    private func handleFinish(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            statusMessage = "没有识别到语音，请再试一次"
            return
        }
        let drafts = VoiceTransactionParser.parse(trimmed)
        guard drafts.contains(where: { ($0.amount ?? 0) > 0 }) else {
            statusMessage = "未识别到有效金额，请再说一次（例如：午饭花了28块5）"
            return
        }
        do {
            let outcomes = try TransactionIngestionService.ingest(drafts, context: context)
            let saved = outcomes.compactMap(\.transaction)
            guard !saved.isEmpty else {
                statusMessage = "识别到金额但未生成新账单（可能重复）"
                return
            }
            savedCount = saved.count
            didSave = true
            onSaved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                dismiss()
            }
        } catch {
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}
