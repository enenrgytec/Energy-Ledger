import Foundation

struct XLSXCell: Sendable {
    let column: Int
    let text: String
    let numericValue: Double?
    let isDate: Bool
    let dateValue: Date?
}

struct XLSXRow: Sendable {
    let index: Int
    let cells: [XLSXCell]

    func cell(_ column: Int) -> XLSXCell? {
        cells.first { $0.column == column }
    }

    func text(_ column: Int) -> String {
        cell(column)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

struct XLSXSheet: Sendable, Identifiable {
    let name: String
    let rows: [XLSXRow]
    var id: String { name }
}

struct XLSXWorkbook: Sendable {
    let fileName: String
    let sheets: [XLSXSheet]
}

enum XLSXReadError: LocalizedError {
    case invalidWorkbook
    case noSheets
    case tooLarge(String)
    case malformedXML(String)

    var errorDescription: String? {
        switch self {
        case .invalidWorkbook: return "无法解析 XLSX 工作簿结构"
        case .noSheets: return "工作簿中没有可读取的工作表"
        case .tooLarge(let reason): return "文件过大：\(reason)"
        case .malformedXML(let reason): return "Excel XML 异常：\(reason)"
        }
    }
}

/// 纯 Swift XLSX 读取器：ZIP 解包 + XMLParser 读取单元格缓存值。
/// 不执行宏、公式或外部链接；公式单元格只读取 <v> 缓存值。
enum XLSXWorkbookReader {
    static let maxFileSize = 30 * 1024 * 1024
    static let maxRowsPerWorkbook = 20_000
    static let maxSheets = 20

    static func read(data: Data, fileName: String) throws -> XLSXWorkbook {
        guard data.count <= maxFileSize else {
            throw XLSXReadError.tooLarge("XLSX 文件超过 \(maxFileSize / 1024 / 1024)MB")
        }
        let files = try ZipArchiveReader.extract(data: data)
        guard let workbookXML = files["xl/workbook.xml"] else { throw XLSXReadError.invalidWorkbook }
        let shared = parseSharedStrings(files["xl/sharedStrings.xml"])
        let styles = parseStyles(files["xl/styles.xml"])
        let dateStyles = styles.dateStyleFlags

        let workbookParser = WorkbookParser()
        parse(workbookXML, with: workbookParser)
        let relsParser = RelationshipsParser()
        if let rels = files["xl/_rels/workbook.xml.rels"] { parse(rels, with: relsParser) }

        let sheetInfos = workbookParser.sheets
        guard !sheetInfos.isEmpty else { throw XLSXReadError.noSheets }
        guard sheetInfos.count <= maxSheets else {
            throw XLSXReadError.tooLarge("工作表数量超过 \(maxSheets)")
        }

        var sheets: [XLSXSheet] = []
        var totalRows = 0
        for (index, info) in sheetInfos.enumerated() {
            let target = relsParser.relationships[info.relationshipID]
            let path = normalizeTarget(target ?? "worksheets/sheet\(index + 1).xml")
            guard let sheetXML = files[path] else { continue }
            let parser = SheetParser(sharedStrings: shared, dateStyleFlags: dateStyles)
            parse(sheetXML, with: parser)
            totalRows += parser.rows.count
            guard totalRows <= maxRowsPerWorkbook else {
                throw XLSXReadError.tooLarge("总行数超过 \(maxRowsPerWorkbook)")
            }
            sheets.append(XLSXSheet(name: info.name, rows: parser.rows))
        }
        guard !sheets.isEmpty else { throw XLSXReadError.noSheets }
        return XLSXWorkbook(fileName: fileName, sheets: sheets)
    }

    private static func parse(_ data: Data, with delegate: XMLParserDelegate) {
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.parse()
    }

    private static func normalizeTarget(_ target: String) -> String {
        var value = target.replacingOccurrences(of: "\\", with: "/")
        while value.hasPrefix("../") { value.removeFirst(3) }
        if value.hasPrefix("/") { value.removeFirst() }
        if value.hasPrefix("xl/") { return value }
        return "xl/" + value
    }

    private static func parseSharedStrings(_ data: Data?) -> [String] {
        guard let data else { return [] }
        let delegate = SharedStringsParser()
        parse(data, with: delegate)
        return delegate.items
    }

    private static func parseStyles(_ data: Data?) -> StylesParser {
        let delegate = StylesParser()
        if let data { parse(data, with: delegate) }
        return delegate
    }

    /// Excel 序列日期（1900 日期系统，已处理 1900 闰年偏移）转 Date。
    static func date(fromExcelSerial serial: Double) -> Date? {
        guard serial > 1, serial < 2_958_465 else { return nil }
        return Date(timeIntervalSince1970: (serial - 25_569.0) * 86_400.0)
    }
}

// MARK: - XML Delegates

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var items: [String] = []
    private var current = ""
    private var inSI = false
    private var inText = false
    private var inPhonetic = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "si": inSI = true; current = ""
        case "rPh": inPhonetic = true
        case "t": if inSI && !inPhonetic { inText = true }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "t": inText = false
        case "rPh": inPhonetic = false
        case "si": items.append(current); current = ""; inSI = false
        default: break
        }
    }
}

private struct SheetInfo {
    let name: String
    let relationshipID: String
}

private final class WorkbookParser: NSObject, XMLParserDelegate {
    var sheets: [SheetInfo] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard elementName == "sheet" else { return }
        let name = attributeDict["name"] ?? "Sheet\(sheets.count + 1)"
        let rid = attributeDict["r:id"] ?? attributeDict["id"] ?? attributeDict["relationship:id"] ?? ""
        sheets.append(SheetInfo(name: name, relationshipID: rid))
    }
}

private final class RelationshipsParser: NSObject, XMLParserDelegate {
    var relationships: [String: String] = [:]

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard elementName == "Relationship",
              let id = attributeDict["Id"],
              let target = attributeDict["Target"] else { return }
        relationships[id] = target
    }
}

private final class StylesParser: NSObject, XMLParserDelegate {
    private var customFormats: [Int: String] = [:]
    private var xfFormatIDs: [Int] = []
    private var inCellXfs = false
    private var inNumFmts = false

    var dateStyleFlags: [Bool] {
        xfFormatIDs.map { formatID in
            if let code = customFormats[formatID] {
                return StylesParser.isDateFormat(code)
            }
            return StylesParser.builtinDateFormats.contains(formatID)
        }
    }

    static let builtinDateFormats: Set<Int> = Set([14, 15, 16, 17, 18, 19, 20, 21, 22, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 45, 46, 47, 50, 51, 52, 53, 54, 55, 56, 57, 58])

    static func isDateFormat(_ code: String) -> Bool {
        // 去掉引号文字、颜色/条件段，避免把 "0.00" 误判为日期
        var cleaned = code
        cleaned = cleaned.replacingOccurrences(of: "\"[^\"]*\"", with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "\\\\.", with: "", options: .regularExpression)
        let lower = cleaned.lowercased()
        if lower.contains("yy") || lower.contains("dd") { return true }
        if lower.contains("d/m") || lower.contains("m/d") || lower.contains("yyyy") { return true }
        if lower.contains("h") && lower.contains("m") { return true }
        if lower.contains("m月") || lower.contains("d日") { return true }
        return false
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "numFmts": inNumFmts = true
        case "numFmt":
            if inNumFmts, let id = attributeDict["numFmtId"].flatMap(Int.init), let code = attributeDict["formatCode"] {
                customFormats[id] = code
            }
        case "cellXfs": inCellXfs = true
        case "xf":
            if inCellXfs {
                let id = attributeDict["numFmtId"].flatMap(Int.init) ?? 0
                xfFormatIDs.append(id)
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "numFmts" { inNumFmts = false }
        if elementName == "cellXfs" { inCellXfs = false }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    let sharedStrings: [String]
    let dateStyleFlags: [Bool]
    var rows: [XLSXRow] = []

    private var currentRowIndex = 0
    private var currentCells: [XLSXCell] = []
    private var currentColumn = 0
    private var cellType = ""
    private var cellStyle = 0
    private var cellRef = ""
    private var hasCell = false
    private var valueText = ""
    private var inlineText = ""
    private var inValue = false
    private var inInlineString = false
    private var inInlineText = false

    init(sharedStrings: [String], dateStyleFlags: [Bool]) {
        self.sharedStrings = sharedStrings
        self.dateStyleFlags = dateStyleFlags
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "row":
            if let r = attributeDict["r"].flatMap(Int.init) {
                currentRowIndex = r
            } else {
                currentRowIndex += 1
            }
            currentCells = []
        case "c":
            hasCell = true
            cellRef = attributeDict["r"] ?? ""
            cellType = attributeDict["t"] ?? ""
            cellStyle = attributeDict["s"].flatMap(Int.init) ?? 0
            currentColumn = SheetParser.columnIndex(from: cellRef) ?? (currentCells.last.map { $0.column + 1 } ?? 0)
            valueText = ""
            inlineText = ""
            inValue = false
            inInlineString = false
            inInlineText = false
        case "v":
            if hasCell { inValue = true; valueText = "" }
        case "is":
            if hasCell { inInlineString = true }
        case "t":
            if inInlineString { inInlineText = true }
        case "f", "rPh":
            break // 不执行公式，不读取拼音注音
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue { valueText += string }
        if inInlineString && inInlineText { inlineText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v": inValue = false
        case "is": inInlineString = false
        case "t": inInlineText = false
        case "c":
            defer { hasCell = false }
            guard hasCell else { return }
            if let cell = makeCell() { currentCells.append(cell) }
        case "row":
            if !currentCells.isEmpty {
                rows.append(XLSXRow(index: currentRowIndex == 0 ? rows.count + 1 : currentRowIndex,
                                    cells: currentCells.sorted { $0.column < $1.column }))
            }
            currentCells = []
        default:
            break
        }
    }

    private func makeCell() -> XLSXCell? {
        let column = currentColumn
        switch cellType {
        case "s":
            let idx = Int(valueText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
            let text = (idx >= 0 && idx < sharedStrings.count) ? sharedStrings[idx] : ""
            guard !text.isEmpty else { return nil }
            return XLSXCell(column: column, text: text, numericValue: nil, isDate: false, dateValue: nil)
        case "inlineStr":
            let text = inlineText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return XLSXCell(column: column, text: text, numericValue: nil, isDate: false, dateValue: nil)
        case "str", "b", "e":
            let text = valueText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return XLSXCell(column: column, text: text, numericValue: nil, isDate: false, dateValue: nil)
        default:
            let raw = valueText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, let number = Double(raw) else {
                if !raw.isEmpty {
                    return XLSXCell(column: column, text: raw, numericValue: nil, isDate: false, dateValue: nil)
                }
                return nil
            }
            let styleIsDate = cellStyle >= 0 && cellStyle < dateStyleFlags.count && dateStyleFlags[cellStyle]
            let date = (styleIsDate || (number >= 20_000 && number <= 60_000 && styleIsDate)) ? XLSXWorkbookReader.date(fromExcelSerial: number) : nil
            let text: String
            if number.rounded() == number && !styleIsDate {
                text = String(Int64(number))
            } else {
                text = raw
            }
            return XLSXCell(column: column, text: text, numericValue: number, isDate: date != nil, dateValue: date)
        }
    }

    /// "AB12" -> 27（0 基列索引）
    static func columnIndex(from reference: String) -> Int? {
        var result = 0
        var found = false
        for scalar in reference.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                result = result * 26 + Int(scalar.value - 64)
                found = true
            } else if scalar.value >= 97 && scalar.value <= 122 {
                result = result * 26 + Int(scalar.value - 96)
                found = true
            } else {
                break
            }
        }
        return found ? result - 1 : nil
    }
}
