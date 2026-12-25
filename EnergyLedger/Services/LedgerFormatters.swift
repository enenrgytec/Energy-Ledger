import Foundation

/// 共享 DateFormatter / 键生成：避免在列表行、分组与刷新中反复创建格式化器。
enum LedgerFormatters {
    static let hourMinute: DateFormatter = make("HH:mm", locale: "zh_CN")
    static let monthDayWeekday: DateFormatter = make("M月d日 EEEE", locale: "zh_CN")
    static let yearMonthDay: DateFormatter = make("yyyy年M月d日", locale: "zh_CN")
    static let yearMonth: DateFormatter = make("yyyy年M月", locale: "zh_CN")
    static let monthDay: DateFormatter = make("M月d日", locale: "zh_CN")
    static let shortDateTime: DateFormatter = make("M月d日 HH:mm", locale: "zh_CN")
    static let shortMonthDay: DateFormatter = make("M/d", locale: "zh_CN")
    static let isoDay: DateFormatter = make("yyyy-MM-dd", locale: "en_US_POSIX")
    static let dayKey: DateFormatter = make("yyyy-MM-dd", locale: "en_US_POSIX")

    private static func make(_ format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        return formatter
    }

    static func dayID(_ day: Date) -> String {
        dayKey.string(from: day)
    }
}
