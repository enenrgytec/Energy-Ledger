#!/usr/bin/env python3
"""生成脱敏的 XLSX 测试夹具（纯 Python 标准库 zipfile，不依赖 openpyxl）。

输出目录：Tests/Fixtures/xlsx/
- wechat_bill.xlsx     微信风格账单：标题行 + 表头 + 支出/收入/退款/失败/空行/重复单号
- bank_simple.xlsx     银行风格流水：日期为 Excel 序列日期 + 正负金额，无收支方向列
- formula_cache.xlsx   公式单元格只读取缓存值，不执行公式
"""
from __future__ import annotations

import datetime as dt
import os
import zipfile
from xml.sax.saxutils import escape

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, "Tests", "Fixtures", "xlsx")


def col_letter(index: int) -> str:
    """0 基列索引 -> Excel 列字母。"""
    result = ""
    value = index
    while True:
        result = chr(65 + value % 26) + result
        value = value // 26 - 1
        if value < 0:
            return result


class SheetBuilder:
    def __init__(self, name: str) -> None:
        self.name = name
        self.rows: list[list[tuple]] = []
        self.shared_strings: list[str] = []
        self.shared_index: dict[str, int] = {}

    def shared(self, text: str) -> int:
        if text not in self.shared_index:
            self.shared_index[text] = len(self.shared_strings) + 1  # 1-based，0 号留给 workbook 标题
            self.shared_strings.append(text)
        return self.shared_index[text]

    def add_row(self, cells: list[tuple]) -> None:
        """cells: (kind, value) kind = 's' 共享字符串 / 'n' 数字 / 'd' 日期序列 / 'f' 公式(值)"""
        self.rows.append(cells)

    def xml(self, remap: dict[int, int] | None = None) -> str:
        out = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
               '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>']
        for r_index, cells in enumerate(self.rows, start=1):
            if not cells:
                continue
            out.append(f'<row r="{r_index}">')
            for c_index, cell in enumerate(cells):
                if cell is None:
                    continue
                kind, value = cell
                ref = f"{col_letter(c_index)}{r_index}"
                if kind == "s":
                    idx = self.shared(str(value))
                    if remap is not None:
                        idx = remap[idx]
                    out.append(f'<c r="{ref}" t="s"><v>{idx}</v></c>')
                elif kind == "n":
                    out.append(f'<c r="{ref}"><v>{value}</v></c>')
                elif kind == "d":
                    out.append(f'<c r="{ref}" s="1"><v>{value}</v></c>')
                elif kind == "f":
                    formula, cached = value
                    out.append(f'<c r="{ref}"><f>{escape(formula)}</f><v>{cached}</v></c>')
                elif kind == "inline":
                    out.append(f'<c r="{ref}" t="inlineStr"><is><t>{escape(str(value))}</t></is></c>')
            out.append("</row>")
        out.append("</sheetData></worksheet>")
        return "".join(out)


def excel_serial(date: dt.date) -> int:
    return (date - dt.date(1899, 12, 30)).days


def write_xlsx(path: str, sheets: list[SheetBuilder]) -> None:
    # 先渲染一次，登记所有共享字符串，再合并去重并生成最终 XML
    for sheet in sheets:
        sheet.xml()
    merged: list[str] = [""]
    merged_index: dict[str, int] = {"": 0}
    remaps: list[dict[int, int]] = []
    for sheet in sheets:
        remap: dict[int, int] = {}
        for old_index, text in enumerate(sheet.shared_strings, start=1):
            if text not in merged_index:
                merged_index[text] = len(merged)
                merged.append(text)
            remap[old_index] = merged_index[text]
        remaps.append(remap)

    content_types = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
        '<Default Extension="xml" ContentType="application/xml"/>',
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>',
        '<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>',
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>',
    ]
    for i in range(1, len(sheets) + 1):
        content_types.append(f'<Override PartName="/xl/worksheets/sheet{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>')
    content_types.append("</Types>")

    root_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>'
    )

    workbook = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>',
    ]
    for i, sheet in enumerate(sheets, start=1):
        workbook.append(f'<sheet name="{escape(sheet.name)}" sheetId="{i}" r:id="rId{i}"/>')
    workbook.append("</sheets></workbook>")

    wb_rels = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
    ]
    for i in range(1, len(sheets) + 1):
        wb_rels.append(
            f'<Relationship Id="rId{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet{i}.xml"/>'
        )
    wb_rels.append(
        f'<Relationship Id="rId{len(sheets) + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>'
    )
    wb_rels.append(
        f'<Relationship Id="rId{len(sheets) + 2}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
    )
    wb_rels.append("</Relationships>")

    shared_xml = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
                  f'<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="{len(merged)}" uniqueCount="{len(merged)}">']
    for text in merged:
        shared_xml.append(f'<si><t xml:space="preserve">{escape(text)}</t></si>')
    shared_xml.append("</sst>")

    styles = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
        '<fills count="1"><fill><patternFill patternType="none"/></fill></fills>'
        '<borders count="1"><border/></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
        '<cellXfs count="2">'
        '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
        '<xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
        '</cellXfs>'
        '</styleSheet>'
    )

    os.makedirs(os.path.dirname(path), exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", "".join(content_types))
        zf.writestr("_rels/.rels", root_rels)
        zf.writestr("xl/workbook.xml", "".join(workbook))
        zf.writestr("xl/_rels/workbook.xml.rels", "".join(wb_rels))
        zf.writestr("xl/sharedStrings.xml", "".join(shared_xml))
        zf.writestr("xl/styles.xml", styles)
        for i, (sheet, remap) in enumerate(zip(sheets, remaps), start=1):
            zf.writestr(f"xl/worksheets/sheet{i}.xml", sheet.xml(remap))


def build_wechat() -> list[SheetBuilder]:
    main = SheetBuilder("微信支付账单")
    main.add_row([("s", "微信支付账单明细（脱敏测试夹具）")])
    headers = ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式",
               "当前状态", "交易单号", "备注"]
    main.add_row([("s", h) for h in headers])

    def row(date, kind, peer, product, direction, amount, method, status, order_id, remark):
        main.add_row([
            ("s", date), ("s", kind), ("s", peer), ("s", product), ("s", direction),
            ("s", amount), ("s", method), ("s", status), ("s", order_id), ("s", remark),
        ])

    row("2026-12-20 12:30:00", "商户消费", "美团外卖", "黄焖鸡米饭", "支出", "¥32.50", "零钱", "支付成功", "4200001000000000000000000001", "午餐")
    row("2026-12-21 09:05:00", "商户消费", "瑞幸咖啡", "生椰拿铁", "支出", "¥18.00", "零钱", "支付成功", "4200001000000000000000000002", "")
    row("2026-12-22 10:00:00", "转账", "张三", "转账", "收入", "¥200.00", "零钱", "已存入零钱", "4200001000000000000000000003", "")
    row("2026-12-23 15:00:00", "商户消费", "某便利店", "日用", "支出", "¥12.00", "零钱", "已全额退款", "4200001000000000000000000004", "")
    row("2026-12-24 08:00:00", "商户消费", "某餐厅", "午餐", "支出", "¥45.00", "零钱", "支付失败", "4200001000000000000000000005", "")
    main.add_row([])  # 空白行
    row("2026-12-25 11:00:00", "商户消费", "京东", "无线鼠标", "支出", "¥59.00", "零钱", "支付成功", "4200001000000000000000000006", "")
    # 与第 3 行相同交易单号，用于验证文件内去重
    row("2026-12-20 12:30:00", "商户消费", "美团外卖", "黄焖鸡米饭", "支出", "¥32.50", "零钱", "支付成功", "4200001000000000000000000001", "重复行")

    note = SheetBuilder("说明")
    note.add_row([("s", "本文件为脱敏测试夹具，不含任何真实交易信息。")])
    return [main, note]


def build_bank() -> list[SheetBuilder]:
    sheet = SheetBuilder("流水")
    sheet.add_row([("s", h) for h in ["交易日期", "摘要", "对方户名", "金额", "余额"]])
    sheet.add_row([
        ("d", excel_serial(dt.date(2026, 12, 1))), ("s", "超市购物"), ("s", "某超市"),
        ("n", "-58.20"), ("n", "9941.80"),
    ])
    sheet.add_row([
        ("d", excel_serial(dt.date(2026, 12, 5))), ("s", "工资"), ("s", "某公司"),
        ("n", "5000.00"), ("n", "14941.80"),
    ])
    sheet.add_row([])
    sheet.add_row([
        ("d", excel_serial(dt.date(2026, 12, 6))), ("s", "水费"), ("s", "某水务"),
        ("n", "-46.50"), ("n", "14895.30"),
    ])
    return [sheet]


def build_formula() -> list[SheetBuilder]:
    sheet = SheetBuilder("公式缓存")
    sheet.add_row([("s", h) for h in ["日期", "商户", "金额", "收/支"]])
    sheet.add_row([
        ("s", "2026-12-24 18:00:00"), ("s", "测试商户"),
        ("f", ("SUM(40,48.8)", "88.8")), ("s", "支出"),
    ])
    return [sheet]


def main() -> None:
    write_xlsx(os.path.join(OUT_DIR, "wechat_bill.xlsx"), build_wechat())
    write_xlsx(os.path.join(OUT_DIR, "bank_simple.xlsx"), build_bank())
    write_xlsx(os.path.join(OUT_DIR, "formula_cache.xlsx"), build_formula())
    for name in ("wechat_bill.xlsx", "bank_simple.xlsx", "formula_cache.xlsx"):
        path = os.path.join(OUT_DIR, name)
        print(f"generated {os.path.relpath(path, ROOT)} ({os.path.getsize(path)} bytes)")


if __name__ == "__main__":
    main()
