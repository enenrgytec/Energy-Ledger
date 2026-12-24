import SwiftUI
import SwiftData

struct AppearanceSettingsView: View {
    @AppStorage(AppConfiguration.DefaultsKey.appearance) private var appearance = "system"

    var body: some View {
        Form {
            Section {
                Picker("外观模式", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色模式").tag("light")
                    Text("深色模式").tag("dark")
                }
                .pickerStyle(.inline)
            } footer: {
                Text("外观设置立即生效，首页、账单、统计、预算与设置页面均完整适配浅色和深色模式。")
            }
        }
        .navigationTitle("外观")
    }
}

struct BudgetPreferencesView: View {
    @AppStorage(AppConfiguration.DefaultsKey.budgetWarningThreshold) private var warningThreshold = 0.8
    @State private var defaultBudgetText = ""
    @State private var savedMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("默认月预算金额", text: $defaultBudgetText)
                    .keyboardType(.decimalPad)
                Button("保存默认月预算") {
                    guard let amount = MoneyFormatter.decimal(from: defaultBudgetText), amount >= 0 else {
                        savedMessage = "请输入有效金额（可填 0 表示不启用默认预算）"
                        return
                    }
                    FinanceCalculationService.setDefaultMonthlyBudget(amount)
                    savedMessage = amount > 0 ? "已保存默认月预算 \(MoneyFormatter.string(amount))" : "已关闭默认月预算"
                }
            } header: {
                Text("默认月预算")
            } footer: {
                Text("某个月没有单独设置预算时，会自动使用默认月预算；在预算页修改某个月的金额不会影响其他月份。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("即将超支提醒阈值")
                        Spacer()
                        Text("\(Int((warningThreshold * 100).rounded()))%").monospacedDigit().foregroundStyle(AppTheme.energyBlue)
                    }
                    Slider(value: $warningThreshold, in: 0.5...0.95, step: 0.05)
                    Text("达到该比例时提示「预算即将用完」；达到 100% 提示用完；超过 100% 提示具体超支金额。超支后仍可正常记账。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            } header: {
                Text("预算提醒阈值")
            }

            Section {
                NavigationLink {
                    NotificationSettingsView()
                } label: {
                    Label("通知权限与提醒开关", systemImage: "bell")
                }
            } header: {
                Text("提醒")
            }

            if let savedMessage {
                Section { Text(savedMessage).font(.caption).foregroundStyle(AppTheme.incomeGreen) }
            }
        }
        .navigationTitle("预算管理设置")
        .onAppear {
            let value = FinanceCalculationService.defaultMonthlyBudget()
            defaultBudgetText = value > 0 ? MoneyFormatter.string(value, showSymbol: false) : ""
        }
    }
}

/// 商户规则管理：展示用户学习到的「商户 → 分类」规则，以及自定义商户/关键词规则。
struct MerchantRulesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \UserClassificationRule.updatedAt, order: .reverse) private var learnedRules: [UserClassificationRule]
    @Query(sort: \MerchantRule.updatedAt, order: .reverse) private var customRules: [MerchantRule]
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @State private var showAddRule = false

    var body: some View {
        List {
            Section {
                if learnedRules.isEmpty {
                    Text("还没有学习记录。修改截图识别或导入账单的分类后，系统会自动记住该商户的分类偏好。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(learnedRules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.originalMerchant).font(.subheadline.weight(.medium))
                            Text("已命中 \(rule.hitCount) 次 · \(rule.applyToFutureTransactions ? "应用于后续交易" : "仅单次")")
                                .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        }
                        Spacer()
                        Text(categoryName(rule.correctedCategoryID))
                            .font(.caption.weight(.medium)).foregroundStyle(AppTheme.energyBlue)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(learnedRules[index]) }
                    try? context.save()
                }
            } header: {
                Text("用户分类学习规则")
            } footer: {
                Text("左滑可删除学习规则；删除后该商户下次将重新按默认规则识别。")
            }

            Section("自定义商户规则") {
                if customRules.isEmpty {
                    Text("可添加“商户/关键词 → 分类”的固定规则，识别时优先级高于平台和通用关键词。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(customRules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.merchantName).font(.subheadline.weight(.medium))
                            Text(keywordsText(rule)).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(2)
                        }
                        Spacer()
                        Text(rule.categoryID.map(categoryName) ?? "未指定分类")
                            .font(.caption.weight(.medium)).foregroundStyle(AppTheme.energyBlue)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(customRules[index]) }
                    try? context.save()
                }
                Button {
                    showAddRule = true
                } label: {
                    Label("新增商户规则", systemImage: "plus.circle")
                }
            }
        }
        .navigationTitle("商户规则")
        .sheet(isPresented: $showAddRule) {
            MerchantRuleEditor(categories: categories.filter { $0.type == .expense })
        }
    }

    private func categoryName(_ id: UUID) -> String {
        categories.first { $0.id == id }?.name ?? "已删除分类"
    }

    private func keywordsText(_ rule: MerchantRule) -> String {
        let keys = rule.keywords.isEmpty ? ["无附加关键词"] : rule.keywords
        return "关键词：" + keys.joined(separator: "、")
    }
}

private struct MerchantRuleEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let categories: [Category]
    @State private var merchantName = ""
    @State private var keywordsText = ""
    @State private var categoryID: UUID?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商户名称（如 学校食堂）", text: $merchantName)
                    TextField("附加关键词，用逗号分隔", text: $keywordsText)
                    Picker("默认分类", selection: $categoryID) {
                        Text("请选择分类").tag(nil as UUID?)
                        ForEach(categories) { Text($0.name).tag(Optional($0.id)) }
                    }
                } footer: {
                    Text("同一商户出现多个关键词时，任一关键词命中即可应用该分类。")
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
            }
            .navigationTitle("新增商户规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let name = merchantName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { error = "请输入商户名称"; return }
                        guard let categoryID else { error = "请选择分类"; return }
                        let keywords = keywordsText
                            .components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        context.insert(MerchantRule(merchantName: name, categoryID: categoryID, direction: .expense, keywords: keywords, isUserDefined: true))
                        try? context.save()
                        dismiss()
                    }.fontWeight(.semibold)
                }
            }
            .onAppear { if categoryID == nil { categoryID = categories.first?.id } }
        }
    }
}
