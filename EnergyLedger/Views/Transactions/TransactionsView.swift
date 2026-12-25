import SwiftUI
import SwiftData

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = TransactionViewModel()
    @State private var selected: Transaction?
    @State private var editing: Transaction?
    @State private var showAdd = false
    @State private var showImport = false
    @State private var showFilters = false
    @State private var showVoice = false
    @State private var photoMode: PhotoBookkeepingMode?

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                actionBar
                summaryBar
                if vm.useMonthFilter || vm.useDateRange {
                    activeDateBar
                }
                transactionList
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("账单")
            .searchable(text: $vm.searchText, prompt: "搜索商户、分类、商品、备注、订单号")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("排序", selection: $vm.sort) {
                            ForEach(TransactionSort.allCases) { Text($0.title).tag($0) }
                        }
                        Button("筛选条件") { showFilters = true }
                        Button("重置全部筛选") { vm.resetFilters() }
                    } label: {
                        Label("排序与筛选", systemImage: activeFilterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .onChange(of: vm.filter) { _, _ in vm.refresh() }
            .onChange(of: vm.searchText) { _, _ in vm.refresh() }
            .onChange(of: vm.sort) { _, _ in vm.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange)) { _ in
                vm.refresh()
            }
            .onAppear { vm.bind(context) }
            .sheet(item: $selected) { tx in
                TransactionDetailView(transaction: tx, categories: vm.categories)
                    .onDisappear { vm.refresh() }
            }
            .sheet(item: $editing) { tx in
                TransactionEditorView(transaction: tx, categories: vm.categories)
            }
            .sheet(isPresented: $showAdd, onDismiss: { vm.refresh() }) {
                TransactionEditorView(transaction: nil, categories: vm.categories.isEmpty ? CategoryRepository.fetchAll(in: context) : vm.categories)
            }
            .sheet(isPresented: $showImport, onDismiss: { vm.refresh() }) {
                NavigationStack { ExcelImportView() }
            }
            .sheet(isPresented: $showVoice, onDismiss: { vm.refresh() }) {
                VoiceBookkeepingView { vm.refresh() }
            }
            .sheet(item: $photoMode, onDismiss: { vm.refresh() }) { mode in
                PhotoBookkeepingView(mode: mode) { vm.refresh() }
            }
            .sheet(isPresented: $showFilters, onDismiss: { vm.refresh() }) {
                TransactionFilterSheet(vm: vm, categories: vm.categories)
            }
            .overlay(alignment: .bottom) {
                if let deleted = vm.lastDeleted {
                    undoBar(deleted)
                        .padding(.horizontal, AppTheme.pagePadding)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: vm.lastDeleted?.id)
        }
    }

    private func undoBar(_ deleted: DeletedTransactionSnapshot) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .font(.subheadline)
                .foregroundStyle(AppTheme.expenseRed)
            Text("已删除 \(deleted.merchant) \(MoneyFormatter.string(deleted.amount))")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("撤销") { vm.undoDelete() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.energyBlue)
            Button {
                vm.dismissUndo()
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassSurface(cornerRadius: 16)
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var activeFilterCount: Int {
        var count = 0
        if vm.filter != .all { count += 1 }
        if vm.selectedCategoryID != nil { count += 1 }
        if vm.sourceFilter != nil { count += 1 }
        if vm.useMonthFilter { count += 1 }
        if vm.useDateRange { count += 1 }
        return count
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showAdd = true
                } label: {
                    Label("记一笔", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.energyBlue)

                Button {
                    showVoice = true
                } label: {
                    Label("语音记账", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.energyBlue)
            }
            HStack(spacing: 8) {
                Button {
                    photoMode = .camera
                } label: {
                    Label("拍照记账", systemImage: "camera.fill")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.energyBlue)

                Button {
                    photoMode = .album
                } label: {
                    Label("相册导入", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.energyBlue)

                Button {
                    showImport = true
                } label: {
                    Label("导入 Excel", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.energyBlue)
            }
        }
        .padding(.horizontal, AppTheme.pagePadding)
        .padding(.top, 2)
    }

    private var summaryBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("筛选结果支出").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                Text(MoneyFormatter.string(vm.totalExpense))
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("筛选结果收入").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                Text(MoneyFormatter.string(vm.totalIncome))
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(AppTheme.incomeGreen).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                showFilters = true
            } label: {
                Label(activeFilterCount > 0 ? "筛选 \(activeFilterCount)" : "筛选", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(AppTheme.energyBlue)
        }
        .padding(.horizontal, AppTheme.pagePadding)
    }

    private var activeDateBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if vm.useMonthFilter {
                    chip("月份：\(LedgerFormatters.yearMonth.string(from: vm.selectedMonth))") { vm.useMonthFilter = false; vm.refresh() }
                }
                if vm.useDateRange {
                    let df = LedgerFormatters.shortMonthDay
                    chip("日期：\(df.string(from: vm.startDate)) - \(df.string(from: vm.endDate))") { vm.useDateRange = false; vm.refresh() }
                }
            }
            .padding(.horizontal, AppTheme.pagePadding)
        }
    }

    private func chip(_ title: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Text(title).font(.caption)
                Image(systemName: "xmark.circle.fill").font(.caption2)
            }
            .foregroundStyle(AppTheme.energyBlue)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(AppTheme.energyBlueSoft, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var transactionList: some View {
        List {
            if vm.sections.isEmpty {
                EmptyStateView(icon: "list.bullet.rectangle", title: "没有符合条件的账单", subtitle: "点击「记一笔」添加，或导入 Excel 历史账单")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(vm.sections) { section in
                Section {
                    ForEach(section.items) { tx in
                        row(tx)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = tx }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { vm.deleteWithUndo(tx) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button { editing = tx } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .tint(AppTheme.energyBlue)
                            }
                    }
                } header: {
                    sectionHeader(section)
                }
            }
            // 历史分页哨兵：滚动到列表底部（历史边界）时自动加载上一批 60 条；短账本首屏会自动补齐
            if vm.hasMoreHistory {
                HStack(spacing: 8) {
                    if vm.isLoadingMore {
                        ProgressView().controlSize(.small)
                        Text("正在加载更早账单…")
                    } else {
                        Text("加载更早账单")
                    }
                }
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .onAppear { vm.loadNextPage() }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// 日期分组标题：左侧「M月d日 星期」，右侧同一行显示当日收入（绿）与支出（红）。
    /// 屏幕较窄时优先保证日期完整，金额文字可等比缩小，但始终保持单行、不换行、不重叠。
    private func sectionHeader(_ section: TransactionSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if section.showsDailyTotals {
                HStack(spacing: 8) {
                    Text("收入 \(MoneyFormatter.string(section.income))")
                        .foregroundStyle(AppTheme.incomeGreen)
                    Text("支出 \(MoneyFormatter.string(section.expense))")
                        .foregroundStyle(AppTheme.expenseRed)
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(0)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("当日收入 \(MoneyFormatter.string(section.income))，支出 \(MoneyFormatter.string(section.expense))")
            }
        }
        .textCase(nil)
        .padding(.vertical, 2)
    }

    private func row(_ tx: Transaction) -> some View {
        HStack(spacing: 11) {
            Image(systemName: vm.category(for: tx.categoryID)?.icon ?? "creditcard")
                .font(.subheadline)
                .frame(width: 38, height: 38)
                .background(AppTheme.energyBlueSoft, in: Circle())
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(tx.merchant)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    if tx.verificationStatus == .needsReview {
                        Text("待核实")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(vm.categoryName(for: tx.categoryID) ?? "未分类") · \(LedgerFormatters.hourMinute.string(from: tx.transactionDate)) · \(tx.type.displayName)")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
                if let method = tx.paymentMethod, !method.isEmpty {
                    Text("\(method) · \(tx.sourceKind.displayName)")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                if tx.hasAmount {
                    AmountText(amount: tx.amount, type: tx.type)
                } else {
                    Text("金额待补充").font(.caption.weight(.medium)).foregroundStyle(.orange)
                }
                Text(tx.status.displayName)
                    .font(.caption2)
                    .foregroundStyle(tx.status == .refunded ? AppTheme.incomeGreen : AppTheme.secondaryText)
            }
        }
        .padding(.vertical, 3)
        .listRowBackground(Color.clear)
    }
}

struct TransactionFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: TransactionViewModel
    let categories: [Category]

    var body: some View {
        NavigationStack {
            Form {
                Section("交易方向") {
                    Picker("类型", selection: $vm.filter) {
                        ForEach(TransactionFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("时间") {
                    Toggle("按月份筛选", isOn: $vm.useMonthFilter)
                    if vm.useMonthFilter {
                        DatePicker("月份", selection: $vm.selectedMonth, displayedComponents: .date)
                    }
                    Toggle("按日期范围筛选", isOn: $vm.useDateRange)
                    if vm.useDateRange {
                        DatePicker("开始日期", selection: $vm.startDate, displayedComponents: .date)
                        DatePicker("结束日期", selection: $vm.endDate, displayedComponents: .date)
                    }
                }
                Section("分类与来源") {
                    Picker("分类", selection: $vm.selectedCategoryID) {
                        Text("全部分类").tag(nil as UUID?)
                        ForEach(categories) { category in
                            Label(category.name, systemImage: category.icon).tag(Optional(category.id))
                        }
                    }
                    Picker("来源", selection: $vm.sourceFilter) {
                        Text("全部来源").tag(nil as TransactionSourceKind?)
                        Text("截图识别").tag(Optional(TransactionSourceKind.screenshot))
                        Text("照片识别").tag(Optional(TransactionSourceKind.photo))
                        Text("语音记账").tag(Optional(TransactionSourceKind.voice))
                        Text("Excel 导入").tag(Optional(TransactionSourceKind.excel))
                        Text("手动记账").tag(Optional(TransactionSourceKind.manual))
                        Text("校园卡识别").tag(Optional(TransactionSourceKind.campusCard))
                    }
                }
                Section {
                    Button("重置全部筛选") { vm.resetFilters() }
                        .foregroundStyle(AppTheme.expenseRed)
                }
            }
            .navigationTitle("账单筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("重置") { vm.resetFilters() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { vm.refresh(); dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}
