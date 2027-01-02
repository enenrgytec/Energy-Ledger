import Foundation
import SwiftData

enum CategoryRepository {
    /// 首次启动写入默认分类；版本升级时仅补齐缺失的默认分类，不覆盖用户已修改的分类。
    static func ensureDefaults(in context: ModelContext) {
        var descriptor = FetchDescriptor<Category>()
        descriptor.sortBy = [SortDescriptor(\Category.sortOrder)]
        let existing = (try? context.fetch(descriptor)) ?? []
        let existingKeys = Set(existing.map { "\($0.type.rawValue)|\($0.name)" })
        var didInsert = false
        for (index, seed) in defaultSeeds.enumerated() {
            let key = "\(seed.type.rawValue)|\(seed.name)"
            if existingKeys.contains(key) { continue }
            let item = Category(
                name: seed.name,
                icon: seed.icon,
                color: seed.color,
                type: seed.type,
                keywords: seed.keywords,
                sortOrder: index
            )
            context.insert(item)
            didInsert = true
        }
        if didInsert { try? context.save() }
    }

    static func fetchAll(in context: ModelContext) -> [Category] {
        var descriptor = FetchDescriptor<Category>()
        descriptor.sortBy = [SortDescriptor(\Category.sortOrder)]
        return (try? context.fetch(descriptor)) ?? []
    }

    static func defaultID(for name: String, type: CategoryType, in context: ModelContext) -> UUID? {
        let predicate = #Predicate<Category> { category in
            category.name == name && category.type == type
        }
        return (try? context.fetch(FetchDescriptor<Category>(predicate: predicate)))?.first?.id
    }

    /// 删除自定义分类前将关联账单迁移到同类型的「其他支出 / 其他收入」，避免账单丢失关联。
    static func deleteSafely(_ category: Category, in context: ModelContext) {
        let fallbackName = category.type == .income ? "其他收入" : "其他支出"
        let fallbackID = fetchAll(in: context).first { $0.name == fallbackName && $0.type == category.type }?.id
        let protected = isProtectedDefault(category)
        // 在内存中匹配，避免 SwiftData 对 Optional UUID 谓词比较失效导致账单未迁移
        let allTransactions = (try? context.fetch(FetchDescriptor<Transaction>())) ?? []
        for tx in allTransactions where tx.categoryID == category.id && !protected {
            tx.categoryID = fallbackID
            tx.verificationStatus = .edited
        }
        let budgets = (try? context.fetch(FetchDescriptor<CategoryBudget>())) ?? []
        for budget in budgets where budget.categoryID == category.id { context.delete(budget) }
        let rules = (try? context.fetch(FetchDescriptor<UserClassificationRule>())) ?? []
        for rule in rules where rule.correctedCategoryID == category.id { context.delete(rule) }
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        for preference in preferences where preference.categoryID == category.id { context.delete(preference) }
        if !protected {
            context.delete(category)
        }
        try? context.save()
    }

    static func isProtectedDefault(_ category: Category) -> Bool {
        guard let seed = defaultSeeds.first(where: { $0.name == category.name && $0.type == category.type }) else {
            return false
        }
        return seed.name == "其他支出" || seed.name == "其他收入"
    }

    static let defaultSeeds: [(name: String, icon: String, color: String, type: CategoryType, keywords: [String])] = [
        ("餐饮美食", "fork.knife", "#FF9500", .expense, ["餐厅", "饭店", "奶茶", "咖啡", "食堂", "外卖", "早餐", "午餐", "晚餐", "夜宵", "火锅", "烧烤", "星巴克", "瑞幸", "蜜雪冰城", "美团外卖", "饿了么", "肯德基", "麦当劳", "汉堡", "炸鸡", "食品", "零食", "牛奶", "饼干", "坚果", "巧克力", "饮料", "饮品", "面包", "水果", "生鲜", "买菜", "菜市场", "大众点评", "淘宝闪购", "米饭", "面条", "麻辣烫", "黄焖鸡"]),
        ("交通出行", "car.fill", "#007AFF", .expense, ["地铁", "公交", "出租车", "网约车", "滴滴", "高德打车", "火车", "高铁", "机票", "航空", "加油", "停车", "共享单车", "哈啰", "12306", "铁路", "船票", "过路费", "ETC"]),
        ("购物消费", "bag.fill", "#FF2D55", .expense, ["超市", "商场", "便利店", "电商", "淘宝", "京东", "拼多多", "天猫", "唯品会", "得物", "服饰", "衣服", "连衣裙", "T恤", "衬衫", "外套", "裤子", "运动鞋", "鞋子", "优衣库", "屈臣氏", "化妆品", "护肤", "箱包", "配饰", "网购", "订单"]),
        ("日常用品", "basket.fill", "#34C759", .expense, ["日用", "洗护", "纸巾", "洗衣液", "药店", "五金", "家居", "宜家", "名创优品", "宠物", "清洁", "收纳"]),
        ("娱乐休闲", "gamecontroller.fill", "#AF52DE", .expense, ["电影", "影院", "游戏", "KTV", "演出", "健身", "游泳", "会员", "视频会员", "音乐", "Steam", "剧本杀", "腾讯视频", "爱奇艺", "网易云音乐", "游戏充值", "点券", "皮肤", "会员充值", "娱乐"]),
        ("学习教育", "book.fill", "#5856D6", .expense, ["书店", "教材", "课程", "培训", "学费", "考试", "网课", "图书馆", "文具", "书籍", "教育", "报名费"]),
        ("医疗健康", "cross.case.fill", "#FF3B30", .expense, ["医院", "诊所", "药房", "体检", "挂号", "牙科", "医保", "药品", "看病", "疫苗", "保健"]),
        ("住房生活", "house.fill", "#8E8E93", .expense, ["房租", "物业", "水费", "电费", "燃气", "宽带", "公积金", "房贷", "水电", "生活缴费", "支付宝生活缴费", "缴费", "家政", "维修"]),
        ("通讯网络", "antenna.radiowaves.left.and.right", "#5AC8FA", .expense, ["话费", "流量", "中国移动", "中国联通", "中国电信", "手机套餐", "手机充值", "话费充值", "通讯", "宽带费", "网络服务"]),
        ("数码产品", "laptopcomputer", "#1C7ED6", .expense, ["Apple", "苹果", "手机", "电脑", "耳机", "键盘", "鼠标", "数码", "小米", "华为", "京东自营", "平板", "显示器", "充电器", "数据线", "数码配件"]),
        ("旅行住宿", "bed.double.fill", "#FF9F0A", .expense, ["酒店", "宾馆", "民宿", "携程", "飞猪", "去哪儿", "Airbnb", "景区", "门票", "旅游", "旅行", "住宿", "机票酒店"]),
        ("生活服务", "wrench.and.screwdriver.fill", "#64D2FF", .expense, ["美团", "理发", "美发", "快递", "洗衣", "维修", "开锁", "摄影", "生活服务", "跑腿", "闪送"]),
        ("其他支出", "ellipsis.circle.fill", "#8E8E93", .expense, []),
        ("工资收入", "banknote.fill", "#34C759", .income, ["工资", "薪资", "发薪", "薪酬", "奖金", "月薪"]),
        ("奖学金", "graduationcap.fill", "#30B0C7", .income, ["奖学金", "助学金", "学费退还"]),
        ("生活费", "house.fill", "#34C759", .income, ["生活费", "家用", "父母转账"]),
        ("红包收入", "gift.fill", "#FF2D55", .income, ["红包", "微信红包", "拼手气", "红包收入"]),
        ("兼职收入", "briefcase.fill", "#AF52DE", .income, ["兼职", "稿费", "外快", "劳务", "报酬", "副业"]),
        ("退款收入", "arrow.uturn.backward.circle.fill", "#64D2FF", .income, ["退款", "退货", "退回", "返还", "退款成功"]),
        ("资金往来", "arrow.left.arrow.right.circle.fill", "#5E5CE6", .expense, ["转账", "人情往来", "借出", "还款", "转出"]),
        ("转账收入", "arrow.down.left.circle.fill", "#5E5CE6", .income, ["转账收入", "收到转账", "转账收款", "转账"]),
        ("资金往来", "arrow.left.arrow.right.circle.fill", "#5E5CE6", .income, ["转账", "人情往来", "收到转账", "还款", "转入"]),
        ("经营收入", "chart.line.uptrend.xyaxis.circle.fill", "#30D158", .income, ["经营", "个体经营", "营业收入", "余额结算"]),
        ("其他收入", "plus.circle.fill", "#8E8E93", .income, [])
    ]
}
