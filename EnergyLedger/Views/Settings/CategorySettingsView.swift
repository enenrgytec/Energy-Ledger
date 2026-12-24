import SwiftUI
import SwiftData

struct CategorySettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @Query(sort: \CategoryPreference.updatedAt, order: .reverse) private var preferences: [CategoryPreference]
    @State private var editing: Category?
    @State private var showNewCategory = false

    var body: some View {
        List {
            Section("默认与自定义分类") {
                ForEach(categories) { category in
                    HStack {
                        Image(systemName: category.icon)
                            .foregroundStyle(AppTheme.energyBlue)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.name).font(.subheadline.weight(.medium))
                            Text(category.keywords.isEmpty ? "无关键词" : category.keywords.prefix(4).joined(separator: "、"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("编辑") {
                            editing = category
                        }
                        .font(.caption)
                    }
                }
            }

            Section {
                Button("新增自定义分类") { showNewCategory = true }
            }

            if !preferences.isEmpty {
                Section("商户分类偏好") {
                    ForEach(preferences) { pref in
                        HStack {
                            Text(pref.merchant).font(.subheadline)
                            Spacer()
                            Text(categoryName(pref.categoryID))
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                }
            }
        }
        .navigationTitle("分类与关键词")
        .sheet(item: $editing) { category in
            CategoryEditorView(category: category)
        }
        .sheet(isPresented: $showNewCategory) {
            CategoryEditorView(category: nil)
        }
    }

    private func categoryName(_ id: UUID) -> String {
        categories.first { $0.id == id }?.name ?? "已删除分类"
    }
}

private struct CategoryEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let category: Category?

    @State private var name = ""
    @State private var icon = "tag.fill"
    @State private var color = "#0A84FF"
    @State private var type: CategoryType = .expense
    @State private var keywordsText = ""
    @State private var error: String?

    private let iconChoices = ["tag.fill", "fork.knife", "car.fill", "bag.fill", "house.fill", "gift.fill", "book.fill", "cross.case.fill", "gamecontroller.fill", "banknote.fill", "basket.fill", "airplane", "pawprint.fill", "cup.and.saucer.fill", "figure.run", "wrench.and.screwdriver.fill"]
    private let colorChoices = ["#0A84FF", "#FF9500", "#FF2D55", "#34C759", "#AF52DE", "#5AC8FA", "#FF3B30", "#8E8E93", "#FF9F0A", "#30B0C7"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("分类名称", text: $name)
                    Picker("类型", selection: $type) {
                        Text("支出").tag(CategoryType.expense)
                        Text("收入").tag(CategoryType.income)
                    }
                    .pickerStyle(.segmented)
                    Picker("图标", selection: $icon) {
                        ForEach(iconChoices, id: \.self) { Label($0, systemImage: $0).tag($0) }
                    }
                    Picker("颜色", selection: $color) {
                        ForEach(colorChoices, id: \.self) { hex in
                            HStack { Circle().fill(Color(hex: hex)).frame(width: 14, height: 14); Text(hex).tag(hex) }
                        }
                    }
                    TextEditor(text: $keywordsText)
                        .frame(height: 120)
                    Text("每行一个关键词，例如：奶茶、咖啡、便利店")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                if let category {
                    if CategoryRepository.isProtectedDefault(category) {
                        Text("默认兜底分类不可删除，避免账单无法归类。")
                            .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    } else {
                        Button("删除分类", role: .destructive) {
                            CategoryRepository.deleteSafely(category, in: context)
                            dismiss()
                        }
                    }
                    Text("删除分类时，已有账单会自动迁移到「其他支出 / 其他收入」，不会丢失数据。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }
            .navigationTitle(category == nil ? "新增分类" : "编辑分类")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                }
            }
            .onAppear {
                if let category {
                    name = category.name
                    icon = category.icon
                    color = category.color
                    type = category.type
                    keywordsText = category.keywords.joined(separator: "\n")
                }
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "请输入分类名称"; return }
        let keywords = keywordsText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let category {
            category.name = trimmed
            category.icon = icon
            category.color = color
            category.type = type
            category.keywords = keywords
        } else {
            let nextOrder = (try? context.fetch(FetchDescriptor<Category>()).count) ?? 0
            context.insert(Category(name: trimmed, icon: icon, color: color, type: type, keywords: keywords, sortOrder: nextOrder))
        }
        try? context.save()
        dismiss()
    }
}


private extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(cleaned, radix: 16) ?? 0x0A84FF
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}
