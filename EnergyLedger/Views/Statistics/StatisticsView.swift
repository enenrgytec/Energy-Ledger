import SwiftUI
import Charts
import SwiftData

struct StatisticsView: View {
    /// 趋势柱一次只显示一个指标，通过「支出 / 收入」选项卡切换，避免并列双柱把金额标签挤在一起。
    private enum TrendMetric: String, CaseIterable {
        case expense = "支出"
        case income = "收入"
    }

    @Environment(\.modelContext) private var context
    @StateObject private var vm = StatisticsViewModel()
    @State private var showDrilldown = false
    @State private var trendMetric: TrendMetric = .expense

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    periodPicker
                    periodNavigator
                    if vm.period == .custom { customRangePicker }
                    summaryGrid
                    trendCard
                    categoryCard
                    merchantCard
                    calendarCard
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 30)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("统计")
            .onAppear { vm.bind(context) }
            .onChange(of: vm.period) { _, _ in vm.refresh() }
            .onChange(of: vm.anchorDate) { _, _ in vm.refresh() }
            .onChange(of: vm.customStart) { _, _ in if vm.period == .custom { vm.refresh() } }
            .onChange(of: vm.customEnd) { _, _ in if vm.period == .custom { vm.refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange)) { _ in
                vm.refresh()
            }
            .sheet(isPresented: $showDrilldown) {
                TransactionDrilldownSheet(
                    title: vm.drilldownTitle,
                    transactions: vm.drilldownTransactions,
                    categories: vm.categories,
                    summary: vm.drilldownSummary,
                    emptyTitle: vm.drilldownEmptyTitle
                )
            }
        }
    }

    private var periodPicker: some View {
        Picker("统计周期", selection: $vm.period) {
            ForEach(StatisticsPeriod.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var periodNavigator: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { vm.step(by: -1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .background(AppTheme.energyBlueSoft, in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.energyBlue)
                .disabled(vm.period == .custom)
                .accessibilityLabel("上一周期")

                Spacer()
                VStack(spacing: 2) {
                    Text(vm.rangeTitle)
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                        .monospacedDigit()
                    Text(periodHint)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()

                Button { vm.step(by: 1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .background(AppTheme.energyBlueSoft, in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.energyBlue)
                .disabled(vm.period == .custom)
                .accessibilityLabel("下一周期")
            }
            if vm.period != .custom {
                HStack(spacing: 10) {
                    DatePicker("选择日期", selection: $vm.anchorDate, displayedComponents: .date)
                        .font(.caption)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                    Text(anchorHint)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Button("回到今天") { vm.goToToday() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.energyBlue)
                }
            }
        }
        .padding(12)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var periodHint: String {
        switch vm.period {
        case .day: return "统计当天 00:00 至次日 00:00 之前的有效交易"
        case .week: return "自然周 · 周一至周日"
        case .month: return "自然月 · 当月 1 日至下月 1 日之前"
        case .year: return "自然年 · 1 月 1 日至次年 1 月 1 日之前"
        case .custom: return "自定义日期范围"
        }
    }

    private var anchorHint: String {
        switch vm.period {
        case .week: return "选择该周内任意一天"
        case .year: return "选择该年内任意一天"
        default: return "统计会跟随所选日期变化"
        }
    }

    private var customRangePicker: some View {
        HStack {
            DatePicker("开始", selection: $vm.customStart, displayedComponents: .date)
            DatePicker("结束", selection: $vm.customEnd, in: vm.customStart..., displayedComponents: .date)
        }
        .font(.caption)
        .padding(12)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var summaryGrid: some View {
        let s = vm.summary
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            metricCard("总支出", s.map { MoneyFormatter.string($0.totalExpense) } ?? "¥0.00", AppTheme.expenseRed)
            metricCard("总收入", s.map { MoneyFormatter.string($0.totalIncome) } ?? "¥0.00", AppTheme.incomeGreen)
            metricCard("净结余", s.map { MoneyFormatter.string($0.net) } ?? "¥0.00", (s?.net ?? 0) >= 0 ? AppTheme.incomeGreen : AppTheme.expenseRed)
            metricCard(vm.averageLabel, s.map { MoneyFormatter.string(vm.period == .year ? $0.averageMonthlyExpense : $0.averageDailyExpense) } ?? "¥0.00", AppTheme.primaryText)
            metricCard("最大单笔消费", s?.maxSingleExpense.map { MoneyFormatter.string($0.amount) } ?? "—", AppTheme.primaryText, caption: s?.maxSingleExpense?.merchant)
            metricCard("高频消费类别", s?.topCategory?.name ?? "—", AppTheme.primaryText, caption: s.map { "\($0.topExpenseCategoryCount) 笔" })
            metricCard("高频消费商户", s?.topMerchants.first?.name ?? "—", AppTheme.primaryText, caption: s?.topMerchants.first.map { "\($0.count) 笔 · \(MoneyFormatter.string($0.amount))" })
            metricCard("退款抵扣", s.map { MoneyFormatter.string($0.refundTotal) } ?? "¥0.00", AppTheme.secondaryText, caption: s.map { "\($0.transactionCount) 笔有效交易" })
        }
    }

    private func metricCard(_ title: String, _ value: String, _ color: Color, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let caption, !caption.isEmpty {
                Text(caption).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(13)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var trendTitle: String {
        switch vm.period {
        case .day: return "当日每小时收支"
        case .week: return "本周每日收支"
        case .month: return "本月每周收支"
        case .year: return "全年每月收支"
        case .custom: return "区间收支趋势"
        }
    }

    private var trendHint: String {
        switch vm.period {
        case .day: return "00时–23时 · 轻点柱子查看该小时账单"
        case .week: return "周一至周日 · 轻点柱子查看当天账单"
        case .month: return "按自然周（裁切到当月）· 轻点柱子查看该周账单"
        case .year: return "1月–12月 · 轻点柱子查看该月账单"
        case .custom: return "轻点柱子查看对应时间范围账单"
        }
    }

    /// 不同数据密度采用不同行数与字号：24 小时分 3 行 × 8 小时，12 个月分 2 行 × 6 个月。
    /// 单指标单柱让每个时间桶独占整格宽度，金额标签可比并列双柱更大、更清晰且互不重叠。
    private struct TrendGrid {
        let chunkSize: Int
        let rowHeight: CGFloat
        let amountFont: CGFloat
        let axisFont: CGFloat
        let rowSpacing: CGFloat
    }

    private var trendGrid: TrendGrid {
        switch vm.period {
        case .day: return TrendGrid(chunkSize: 8, rowHeight: 92, amountFont: 9, axisFont: 9.5, rowSpacing: 8)
        case .week: return TrendGrid(chunkSize: 7, rowHeight: 184, amountFont: 10, axisFont: 10.5, rowSpacing: 0)
        case .month: return TrendGrid(chunkSize: 6, rowHeight: 180, amountFont: 10.5, axisFont: 11, rowSpacing: 0)
        case .year: return TrendGrid(chunkSize: 6, rowHeight: 100, amountFont: 9.5, axisFont: 10, rowSpacing: 6)
        case .custom: return TrendGrid(chunkSize: 6, rowHeight: 160, amountFont: 9.5, axisFont: 10, rowSpacing: 6)
        }
    }

    private var trendMetricColor: Color {
        trendMetric == .expense ? AppTheme.expenseRed : AppTheme.incomeGreen
    }

    private func trendValue(_ point: ChartPoint) -> Double {
        trendMetric == .expense ? point.expense : point.income
    }

    private func trendAmount(_ point: ChartPoint) -> String {
        trendMetric == .expense ? point.expenseLabel : point.incomeLabel
    }

    private func trendActive(_ point: ChartPoint) -> Bool {
        trendMetric == .expense ? point.expenseDecimal > 0 : point.incomeDecimal > 0
    }

    private func trendRows(_ grid: TrendGrid) -> [[ChartPoint]] {
        let points = vm.points
        guard !points.isEmpty else { return [] }
        return stride(from: 0, to: points.count, by: grid.chunkSize).map { start in
            Array(points[start..<min(start + grid.chunkSize, points.count)])
        }
    }

    private var trendCard: some View {
        let grid = trendGrid
        let rows = trendRows(grid)
        let peak = vm.points.reduce(0.0) { max($0, trendValue($1)) }
        // 为柱顶金额标签预留纵向空间（最高柱上方留出约 30% 余量），避免标签被图表顶部裁切
        let yMax = max(1.0, peak * 1.30)
        let rowsHeight = CGFloat(rows.count) * grid.rowHeight + CGFloat(max(0, rows.count - 1)) * grid.rowSpacing
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(trendTitle).font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer(minLength: 8)
                Picker("柱状图指标", selection: $trendMetric) {
                    ForEach(TrendMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
                .accessibilityLabel("柱状图指标")
            }
            Text(trendHint).font(.caption2).foregroundStyle(AppTheme.secondaryText)
            if rows.isEmpty {
                EmptyStateView(icon: "chart.bar.xaxis", title: "当前周期暂无收支", subtitle: "记账后会自动生成完整时间桶（零消费显示 ¥0.00）")
            } else {
                GeometryReader { geo in
                    // 左侧纵轴占约 36pt，剩余宽度均分给每行的每个时间桶；单柱时标签占整格的 90%，清晰不相邻重叠
                    let plotWidth = max(140, geo.size.width - 36)
                    VStack(spacing: grid.rowSpacing) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            let slot = plotWidth / CGFloat(max(row.count, 1))
                            let labelWidth = max(12, slot * 0.90)
                            trendRow(row, grid: grid, yMax: yMax, labelWidth: labelWidth)
                        }
                    }
                }
                .frame(height: max(rowsHeight, grid.rowHeight))
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func trendRow(_ points: [ChartPoint], grid: TrendGrid, yMax: Double, labelWidth: CGFloat) -> some View {
        let labels = points.map(\.label)
        let metricTitle = trendMetric.rawValue
        let barColor = trendMetricColor
        let axisFont = grid.axisFont
        return Chart(points) { point in
            BarMark(x: .value("时间", point.label), y: .value(metricTitle, trendValue(point)))
                .foregroundStyle(barColor)
                .cornerRadius(4)
                // 柱子的无障碍标签与柱顶金额标签一致（Swift Charts 不把 annotation 文本放进辅助功能树）
                .accessibilityLabel("\(point.label) \(metricTitle) \(trendAmount(point))")
                .annotation(position: .top, alignment: .center, spacing: 2) {
                    amountTag(trendAmount(point), active: trendActive(point), color: barColor, fontSize: grid.amountFont, width: labelWidth)
                }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: labels)
        .chartYScale(domain: 0...yMax)
        .chartPlotStyle { plotArea in
            plotArea.padding(.top, 2)
        }
        .chartXAxis {
            AxisMarks(values: labels) { value in
                AxisValueLabel {
                    if let label = value.as(String.self) {
                        Text(label)
                            .font(.system(size: axisFont, weight: .medium, design: .rounded))
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3))
        }
        .frame(height: grid.rowHeight)
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let plotAnchor = proxy.plotFrame {
                    let frame = geo[plotAnchor]
                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                            .gesture(
                                SpatialTapGesture()
                                    .onEnded { value in
                                        handleTrendTap(at: value.location, in: frame, points: points)
                                    }
                            )
                        // 单柱按时间桶宽度铺一层透明辅助功能元素，逐桶暴露「时间 支出/收入 金额」；
                        // allowsHitTesting(false) 保证点击仍落到下方柱形区域并命中同一时间桶。
                        ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                            let slot = frame.width / CGFloat(max(points.count, 1))
                            Color.clear
                                .frame(width: slot, height: frame.height)
                                .position(x: frame.minX + slot * CGFloat(index) + slot / 2, y: frame.midY)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(point.label) \(metricTitle) \(trendAmount(point))")
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
    }

    private func amountTag(_ text: String, active: Bool, color: Color, fontSize: CGFloat, width: CGFloat) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .foregroundStyle(active ? color : AppTheme.secondaryText)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.45)
            .frame(width: width)
    }

    /// 单击柱子：按横向位置定位到该行对应的时间桶（小时 / 天 / 周 / 月），只打开该桶自身范围的账单。
    private func handleTrendTap(at location: CGPoint, in frame: CGRect, points: [ChartPoint]) {
        guard !points.isEmpty, frame.width > 0 else { return }
        let relativeX = min(max(location.x - frame.minX, 0), frame.width - 0.001)
        let slot = frame.width / CGFloat(points.count)
        let index = min(points.count - 1, max(0, Int(relativeX / slot)))
        vm.select(point: points[index])
        showDrilldown = true
    }

    private var categoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("消费类别占比").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                if !vm.shares.isEmpty {
                    Text("轻点分类查看账单").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
            }
            if vm.shares.isEmpty {
                EmptyStateView(icon: "chart.pie", title: "暂无分类数据", subtitle: "产生支出后会按分类汇总")
            } else {
                HStack(spacing: 14) {
                    CategoryDonutChart(
                        shares: vm.shares,
                        centerTitle: "总支出",
                        centerValue: MoneyFormatter.string(vm.summary?.totalExpense ?? 0)
                    ) { share in
                        vm.selectCategory(share)
                        showDrilldown = true
                    }
                    .frame(width: 158, height: 158)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("分类数").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        Text("\(vm.shares.count)").font(.title3.weight(.semibold)).foregroundStyle(AppTheme.primaryText)
                        if let top = vm.shares.first {
                            Text("最高：\(top.name)").font(.caption).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                            Text(String(format: "占比 %.1f%%", top.ratio * 100)).font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        }
                        Text("单击圆环扇区或下方分类").font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(vm.shares.prefix(10)) { share in
                    Button {
                        vm.selectCategory(share)
                        showDrilldown = true
                    } label: {
                        VStack(spacing: 5) {
                            HStack {
                                Circle().fill(AppTheme.color(hex: share.color)).frame(width: 10, height: 10)
                                Image(systemName: share.icon).font(.caption).foregroundStyle(AppTheme.energyBlue)
                                Text(share.name).font(.subheadline).foregroundStyle(AppTheme.primaryText)
                                Spacer()
                                Text(MoneyFormatter.string(share.amount))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).monospacedDigit()
                                Text(String(format: "%.1f%%", share.ratio * 100))
                                    .font(.caption2).foregroundStyle(AppTheme.secondaryText).monospacedDigit()
                                    .frame(width: 44, alignment: .trailing)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(AppTheme.separator.opacity(0.5))
                                    Capsule().fill(AppTheme.energyBlue)
                                        .frame(width: max(4, geo.size.width * min(1, share.ratio)))
                                }
                            }
                            .frame(height: 5)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var merchantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("高频消费商户").font(.headline).foregroundStyle(AppTheme.primaryText)
            let merchants = vm.summary?.topMerchants ?? []
            if merchants.isEmpty {
                Text("暂无商户数据").font(.caption).foregroundStyle(AppTheme.secondaryText)
            } else {
                ForEach(Array(merchants.enumerated()), id: \.element.id) { index, merchant in
                    HStack {
                        Text("\(index + 1)").font(.caption.weight(.bold)).foregroundStyle(AppTheme.energyBlue)
                            .frame(width: 20)
                        Text(merchant.name).font(.subheadline).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                        Spacer()
                        Text("\(merchant.count) 笔").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        Text(MoneyFormatter.string(merchant.amount))
                            .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).monospacedDigit()
                    }
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var calendarCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每日消费日历").font(.headline).foregroundStyle(AppTheme.primaryText)
            Text("轻点任意日期查看当天消费明细 · 颜色越深代表当日消费越高").font(.caption2).foregroundStyle(AppTheme.secondaryText)
            let maxExpense = vm.calendarCells.map(\.expense).max() ?? 0
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { w in
                    Text(w).font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(vm.calendarCells) { cell in
                    if let date = cell.date {
                        // 2.8：每个日期使用独立 Button 点击区域（含零消费日），轻点即打开该自然日明细；
                        // 颜色仅为背景提示，不叠加装饰层、不使用长按手势，不拦截点击。
                        Button {
                            vm.select(day: date)
                            showDrilldown = true
                        } label: {
                            VStack(spacing: 1) {
                                Text("\(cell.day)").font(.caption2.weight(.medium)).foregroundStyle(cell.expense > 0 ? .white : AppTheme.primaryText)
                                if cell.expense > 0 {
                                    Text(shortMoney(cell.expense)).font(.system(size: 8, weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(calendarColor(cell.expense, maxValue: maxExpense), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("calendar-day-\(cell.day)")
                        .accessibilityLabel("\(StatisticsService.dayDetailTitle(for: date)) 支出\(MoneyFormatter.string(cell.expense))，轻点查看当天明细")
                        .id(date)
                    } else {
                        Color.clear.frame(minHeight: 34)
                    }
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func shortMoney(_ amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        if value >= 1000 { return String(format: "%.1fk", value / 1000) }
        return String(format: "%.0f", value)
    }

    private func calendarColor(_ expense: Decimal, maxValue: Decimal) -> Color {
        guard expense > 0, maxValue > 0 else { return AppTheme.separator.opacity(0.35) }
        let ratio = NSDecimalNumber(decimal: expense / maxValue).doubleValue
        return AppTheme.energyBlue.opacity(0.28 + 0.72 * min(1, Swift.max(0, ratio)))
    }
}

/// 分类圆环图：Canvas 绘制真实占比，单击扇区按角度命中分类并打开账单。
private struct CategoryDonutChart: View {
    let shares: [CategoryShare]
    let centerTitle: String
    let centerValue: String
    let onSelect: (CategoryShare) -> Void
    @State private var selectedID: UUID?

    private var totalRatio: Double {
        let total = shares.reduce(0.0) { $0 + max(0, $1.ratio) }
        return total > 0 ? total : 1
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let outer = max(24, side / 2 - 6)
            let inner = outer * 0.58
            ZStack {
                Canvas { context, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    var start = -Double.pi / 2
                    for share in shares {
                        let ratio = max(0, share.ratio) / totalRatio
                        let sweep = ratio * 2 * Double.pi
                        guard sweep > 0.0008 else { continue }
                        var path = Path()
                        path.addArc(center: c, radius: outer, startAngle: .radians(start), endAngle: .radians(start + sweep), clockwise: false)
                        path.addArc(center: c, radius: inner, startAngle: .radians(start + sweep), endAngle: .radians(start), clockwise: true)
                        path.closeSubpath()
                        let color = AppTheme.color(hex: share.color)
                        context.fill(path, with: .color(color.opacity(selectedID == share.id ? 1.0 : 0.9)), style: FillStyle(eoFill: true))
                        // 扇区之间留一条细缝，让圆环层次更清晰
                        var divider = Path()
                        divider.move(to: CGPoint(x: c.x + cos(start) * inner, y: c.y + sin(start) * inner))
                        divider.addLine(to: CGPoint(x: c.x + cos(start) * outer, y: c.y + sin(start) * outer))
                        context.stroke(divider, with: .color(.white.opacity(0.45)), lineWidth: 1)
                        start += sweep
                    }
                }
                .contentShape(Circle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            let dx = value.location.x - center.x
                            let dy = value.location.y - center.y
                            let distance = sqrt(dx * dx + dy * dy)
                            guard distance >= inner && distance <= outer + 12 else { return }
                            var angle = atan2(Double(dx), Double(-dy))
                            if angle < 0 { angle += 2 * Double.pi }
                            let progress = angle / (2 * Double.pi)
                            var cumulative = 0.0
                            for share in shares {
                                cumulative += max(0, share.ratio) / totalRatio
                                if progress <= cumulative {
                                    selectedID = share.id
                                    onSelect(share)
                                    return
                                }
                            }
                        }
                )
                VStack(spacing: 2) {
                    Text(centerTitle).font(.system(size: 10, weight: .medium)).foregroundStyle(AppTheme.secondaryText)
                    Text(centerValue)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(AppTheme.primaryText)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                .frame(width: inner * 1.45)
                .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("分类消费占比圆环图")
        .accessibilityValue(shares.map { "\($0.name) \(Int($0.ratio * 100))%" }.joined(separator: "，"))
    }
}

struct TransactionDrilldownSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let transactions: [Transaction]
    let categories: [Category]
    /// 顶部汇总：与 transactions 使用完全相同的日期范围，由 FinanceCalculationService 统一计算
    var summary: FinanceRangeSummary? = nil
    /// 空白日期的空状态标题（如「这一天还没有记账记录」）
    var emptyTitle: String? = nil

    private var categoryLookup: [UUID: Category] {
        Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
    }

    var body: some View {
        let lookup = categoryLookup
        return NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(title.isEmpty ? "收支详情" : title) · 收支详情")
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                            .accessibilityIdentifier("drilldown-range-title")
                        HStack(spacing: 10) {
                            summaryMetric(title: "总支出", value: summary?.totalExpense ?? 0, color: AppTheme.expenseRed)
                            summaryMetric(title: "总收入", value: summary?.totalIncome ?? 0, color: AppTheme.incomeGreen)
                            summaryMetric(
                                title: "净结余",
                                value: summary?.net ?? 0,
                                color: (summary?.net ?? 0) >= 0 ? AppTheme.incomeGreen : AppTheme.expenseRed
                            )
                            summaryMetric(
                                title: "交易笔数",
                                value: Decimal(transactions.count),
                                color: AppTheme.primaryText,
                                display: "\(transactions.count) 笔"
                            )
                        }
                        Text("共 \(transactions.count) 笔账单 · 汇总按有效收支计算（转账与方向未知不计入，退款冲减支出）")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                }
                if transactions.isEmpty {
                    EmptyStateView(
                        icon: "doc.text.magnifyingglass",
                        title: emptyTitle ?? "该时间段没有账单",
                        subtitle: emptyTitle == nil ? "换一个周期或数据点试试" : "这一天没有支出或收入记录"
                    )
                    .listRowBackground(Color.clear)
                }
                ForEach(transactions) { tx in
                    NavigationLink {
                        TransactionDetailView(transaction: tx, categories: categories)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tx.merchant).font(.subheadline.weight(.medium))
                                Text("\(lookup[tx.categoryID ?? UUID()]?.name ?? "未分类") · \(LedgerFormatters.shortDateTime.string(from: tx.transactionDate))")
                                    .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                            }
                            Spacer()
                            AmountText(amount: tx.amount, type: tx.type)
                        }
                    }
                }
            }
            .navigationTitle(title.isEmpty ? "账单明细" : "账单明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
    }

    private func summaryMetric(title: String, value: Decimal, color: Color, display: String? = nil) -> some View {
        let text = display ?? MoneyFormatter.string(value)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
            Text(text)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel("\(title) \(text)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }
}
