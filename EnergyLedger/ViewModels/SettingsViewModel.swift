import Foundation
import SwiftData
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var pendingCount: Int = 0
    @Published var transactionCount: Int = 0
    @Published var lastTestSummary: String?
    @Published var isTesting = false
    @Published var lastTestSucceeded: Bool {
        didSet {
            UserDefaults.standard.set(lastTestSucceeded, forKey: AppConfiguration.DefaultsKey.lastTestSucceeded)
            UserDefaults.standard.set(Date(), forKey: AppConfiguration.DefaultsKey.lastTestDate)
        }
    }

    private var context: ModelContext?

    init() {
        lastTestSucceeded = UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.lastTestSucceeded)
    }

    func bind(_ context: ModelContext) {
        self.context = context
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let legacy = TransactionRepository.fetchPending(in: context).count
        let all = TransactionRepository.fetchAll(in: context)
        let review = all.filter { $0.verificationStatus == .needsReview && $0.status != .failed }.count
        pendingCount = legacy + review
        transactionCount = all.count
    }

    @discardableResult
    func testRecognition(imageData: Data) async -> String {
        guard let context else { return "数据库未就绪" }
        isTesting = true
        defer { isTesting = false }
        do {
            let outcome = try await TransactionService.process(imageData: imageData, context: context)
            lastTestSucceeded = true
            refresh()
            let text = outcome.summary
            lastTestSummary = text
            return text
        } catch {
            lastTestSucceeded = false
            let text = "测试失败：\(error.localizedDescription)"
            lastTestSummary = text
            return text
        }
    }

    func deleteAllData() {
        guard let context else { return }
        try? TransactionRepository.deleteAll(in: context)
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }
}
