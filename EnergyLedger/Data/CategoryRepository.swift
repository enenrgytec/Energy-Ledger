import Foundation
import SwiftData

enum CategoryRepository {
    static func ensureDefaults(in context: ModelContext) {
        var descriptor = FetchDescriptor<Category>()
        descriptor.sortBy = [SortDescriptor(\Category.sortOrder)]
        let existing = (try? context.fetch(descriptor)) ?? []
        if !existing.isEmpty { return }

        for (index, seed) in defaultSeeds.enumerated() {
            let item = Category(
                name: seed.name,
                icon: seed.icon,
                color: seed.color,
                type: seed.type,
                keywords: seed.keywords,
                sortOrder: index
            )
            context.insert(item)
        }
        try? context.save()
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

    static let defaultSeeds: [(name: String, icon: String, color: String, type: CategoryType, keywords: [String])] = [
        ("餐饮美食", "fork.knife", "#FF9500", .expense, ["餐厅", "饭店", "奶茶", "咖啡", "食堂", "外卖", "早餐", "午餐", "晚餐", "火锅", "烧烤", "星巴克", "瑞幸", "蜜雪冰城", "美团外卖", "饿了么", "肯德基", "麦当劳"]),
        ("交通出行", "car.fill", "#007AFF", .expense, ["地铁", "公交", "出租车", "网约车", "滴滴", "火车", "高铁", "机票", "加油", "停车", "共享单车", "哈啰", "12306"]),
        ("购物消费", "bag.fill", "#FF2D55", .expense, ["超市", "商场", "便利店", "电商", "淘宝", "京东", "拼多多", "天猫", "唯品会", "服饰", "优衣库", "屈臣氏"]),
        ("日常用品", "basket.fill", "#34C759", .expense, ["日用", "洗护", "纸巾", "洗衣液", "药店", "五金", "家居", "宜家", "名创优品"]),
        ("娱乐休闲", "gamecontroller.fill", "#AF52DE", .expense, ["电影", "影院", "游戏", "KTV", "演出", "健身", "游泳", "会员", "视频会员", "音乐", "Steam", "剧本杀"]),
        ("学习教育", "book.fill", "#5856D6", .expense, ["书店", "教材", "课程", "培训", "学费", "考试", "网课", "图书馆", "文具"]),
        ("医疗健康", "cross.case.fill", "#FF3B30", .expense, ["医院", "诊所", "药房", "体检", "挂号", "牙科", "医保"]),
        ("住房生活", "house.fill", "#8E8E93", .expense, ["房租", "物业", "水费", "电费", "燃气", "宽带", "公积金", "房贷"]),
        ("通讯网络", "antenna.radiowaves.left.and.right", "#5AC8FA", .expense, ["话费", "充值", "流量", "中国移动", "中国联通", "中国电信", "手机套餐"]),
        ("数码产品", "laptopcomputer", "#1C7ED6", .expense, ["Apple", "苹果", "手机", "电脑", "耳机", "键盘", "数码", "小米", "华为", "京东自营"]),
        ("旅行住宿", "bed.double.fill", "#FF9F0A", .expense, ["酒店", "宾馆", "民宿", "携程", "飞猪", "去哪儿", "Airbnb", "景区", "门票"]),
        ("其他支出", "ellipsis.circle.fill", "#8E8E93", .expense, []),
        ("工资收入", "banknote.fill", "#34C759", .income, ["工资", "薪资", "发薪", "薪酬", "奖金"]),
        ("奖学金", "graduationcap.fill", "#30B0C7", .income, ["奖学金", "助学金", "学费退还"]),
        ("生活费", "house.fill", "#34C759", .income, ["生活费", "家用", "父母转账"]),
        ("红包收入", "gift.fill", "#FF2D55", .income, ["红包", "微信红包", "拼手气", "转账收入"]),
        ("兼职收入", "briefcase.fill", "#AF52DE", .income, ["兼职", "稿费", "外快", "劳务", "报酬"]),
        ("退款收入", "arrow.uturn.backward.circle.fill", "#64D2FF", .income, ["退款", "退货", "退回", "返还"]),
        ("其他收入", "plus.circle.fill", "#8E8E93", .income, [])
    ]
}
