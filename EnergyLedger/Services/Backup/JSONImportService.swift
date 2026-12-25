import Foundation

/// 旧版 / 新版独立 JSON 备份导入入口。
///
/// 具体解析逻辑位于独立的 `LegacyJSONMigrationService`：兼容 v1
/// （transactions / categories / budgets 子集，旧字段名与旧日期/金额格式）
/// 与 v2（完整数据 + 设置，不含附件字节）。本类型保留稳定入口，供
/// `BackupService.parse` 与历史测试调用。
enum JSONImportService {
    static func parse(data: Data, now: Date = Date()) throws -> BackupImportCandidate {
        try LegacyJSONMigrationService.migrate(data: data, now: now)
    }

    /// 旧版 v1 金额文本（可能带千分位与货币符号）→ Decimal；非法返回 nil。
    static func decimalFromBackupText(_ raw: String) -> Decimal? {
        LegacyJSONMigrationService.decimalFromBackupText(raw)
    }
}
