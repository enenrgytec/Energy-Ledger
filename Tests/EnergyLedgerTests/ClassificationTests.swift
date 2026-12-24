import XCTest
import SwiftData
@testable import EnergyLedger

final class ClassificationTests: XCTestCase {
    private var categories: [EnergyLedger.Category] {
        CategoryRepository.defaultSeeds.enumerated().map { index, seed in
            EnergyLedger.Category(name: seed.name, icon: seed.icon, color: seed.color, type: seed.type,
                     keywords: seed.keywords, sortOrder: index)
        }
    }

    func testDefaultKeywordClassification() {
        let result = CategoryClassifier.classify(merchant: "瑞幸咖啡", categories: categories)
        XCTAssertEqual(result.categoryName, "餐饮美食")
        XCTAssertEqual(result.source, "关键词")
    }

    func testLongestKeywordWins() {
        var custom = categories
        custom.append(EnergyLedger.Category(name: "品牌咖啡", icon: "cup.and.saucer.fill", color: "#0A84FF", type: .expense, keywords: ["瑞幸咖啡"]))
        let result = CategoryClassifier.classify(merchant: "瑞幸咖啡", categories: custom)
        XCTAssertEqual(result.categoryName, "品牌咖啡", "更长关键词得分更高")
    }

    func testUserPreferenceOverridesKeywords() {
        let cats = categories
        let coffeeID = letcats.first { $0.name == "餐饮美食" }!.id
        let pref = CategoryPreference(merchant: "瑞幸咖啡", categoryID: coffeeID)
        let result = CategoryClassifier.classify(merchant: "瑞幸咖啡", categories: letcats, preferences: [pref])
        XCTAssertEqual(result.source, "用户偏好")
        XCTAssertEqual(result.score, 1.0)
    }

    func testCustomCategoryKeyword() {
        var custom = categories
        custom.append(EnergyLedger.Category(name: "宠物", icon: "pawprint.fill", color: "#FF9500", type: .expense, keywords: ["宠物医院", "猫粮"]))
        let result = CategoryClassifier.classify(merchant: "猫粮专营店", categories: custom)
        XCTAssertEqual(result.categoryName, "宠物")
    }

    func testIncomeCategory() {
        let result = CategoryClassifier.classify(merchant: "工资发放", type: .income, categories: categories)
        XCTAssertEqual(result.categoryName, "工资收入")
    }

    func testFallback() {
        let result = CategoryClassifier.classify(merchant: "未知个体户", categories: categories)
        XCTAssertEqual(result.categoryName, "其他支出")
        XCTAssertEqual(result.source, "默认")
    }
}
