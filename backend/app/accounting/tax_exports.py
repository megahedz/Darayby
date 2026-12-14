"""
Excel export of the four tax returns (FEATURE_TAX_RETURNS_PAYROLL.md §3).

Layout of every generated file — the ETA template convention:
    row 1 = Arabic headers
    row 2 = system field codes
    row 3.. = data (one row per document line / deduction / employee)

The official .xlsx templates of the Authority are committed under
`backend/app/report_templates/` (Sales_Template.xlsx, Purchase_Template.xlsx
and the form-41 sheet — see the README there for the source links). Row 1 and
the field-code row 2 are read from those files, so the exported CSV/XLSX match
the official template column for column. The mapping tables in
`tax_returns.py` stay as the fallback when a template file is missing.
"""
from __future__ import annotations

import io
import zipfile
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Optional

from sqlalchemy.orm import Session

from app.models.tax import TaxReturnExport
from app.accounting.erp_posting import money
from app.accounting.tax_returns import (
    PAYROLL_COLUMNS, PAYROLL_EXPORT_CODES, RETURN_LABELS, WHT41_COLUMNS,
    VAT_PURCHASES_COLUMNS, VAT_SALES_COLUMNS, TaxReturnError, is_locked,
    payroll_preview, vat_preview, wht_preview,
)

TEMPLATE_DIR = Path(__file__).resolve().parent.parent / "report_templates"

# (file name in report_templates/, sheet name inside the official file)
TEMPLATE_FILES = {
    "vat-sales": ("vat_sales_template.xlsx", "Sales Invoices"),
    "vat-purchases": ("vat_purchases_template.xlsx", "Purchase Invoices"),
    "wht-41": ("form41_wht_template.xlsx", "Sheet1"),
    "payroll": ("payroll_private_sector_template.xlsx", "نموذج القطاع الخاص"),
}

# The ETA portal also hands out the same headers as CSV; both are accepted.
TEMPLATE_CSV = {
    "vat-sales": "vat_sales_template__sheet1.csv",
    "vat-purchases": "vat_purchases_template.csv",
    "wht-41": "form41_wht_template.csv",
    "payroll": "payroll_private_sector_template.csv",
}


class TaxExportError(TaxReturnError):
    """Export refused (blocking errors or a locked period)."""


# ======================================================================
# Minimal xlsx writer (same dependency-free approach as exports.build_xlsx)
# ======================================================================
def _esc(v: Any) -> str:
    s = "" if v is None else str(v)
    return (s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace('"', "&quot;"))


def _col(idx: int) -> str:
    out = ""
    idx += 1
    while idx:
        idx, rem = divmod(idx - 1, 26)
        out = chr(65 + rem) + out
    return out


def _sheet_name(name: str) -> str:
    cleaned = "".join(c for c in name if c not in r"[]:*?/\\")
    return (cleaned or "ورقة")[:31]


def _cell(v: Any, ref: str) -> str:
    if isinstance(v, Decimal):
        return f'<c r="{ref}" s="4"><v>{v}</v></c>'
    if isinstance(v, bool):
        return f'<c r="{ref}" t="inlineStr" s="2"><is><t>{_esc("نعم" if v else "لا")}</t></is></c>'
    if isinstance(v, int):
        return f'<c r="{ref}" s="4"><v>{v}</v></c>'
    if isinstance(v, date):
        return f'<c r="{ref}" t="inlineStr" s="2"><is><t>{v.strftime("%d.%m.%Y")}</t></is></c>'
    return f'<c r="{ref}" t="inlineStr" s="2"><is><t>{_esc(v)}</t></is></c>'


STYLES = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font>'
    '<font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
    '<fills count="3"><fill><patternFill patternType="none"/></fill>'
    '<fill><patternFill patternType="gray125"/></fill>'
    '<fill><patternFill patternType="solid"><fgColor rgb="FFE3F3EF"/><bgColor indexed="64"/></patternFill></fill></fills>'
    '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
    '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    '<cellXfs count="5">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
    '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1">'
    '<alignment horizontal="center" vertical="center"/></xf>'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1">'
    '<alignment horizontal="right"/></xf>'
    '<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>'
    '<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1">'
    '<alignment horizontal="right"/></xf>'
    '</cellXfs>'
    '</styleSheet>'
)


def build_xlsx(sheet: str, headers_ar: list[str], codes: list[str],
               rows: list[list[Any]]) -> bytes:
    """One sheet with the ETA two-row header and the data from row 3."""
    xml_rows: list[str] = []
    xml_rows.append('<row r="1">' + "".join(
        f'<c r="{_col(i)}1" t="inlineStr" s="1"><is><t>{_esc(h)}</t></is></c>'
        for i, h in enumerate(headers_ar)) + '</row>')
    xml_rows.append('<row r="2">' + "".join(
        f'<c r="{_col(i)}2" t="inlineStr" s="1"><is><t>{_esc(c)}</t></is></c>'
        for i, c in enumerate(codes)) + '</row>')
    for ri, row in enumerate(rows, start=3):
        cells = "".join(
            _cell(v, f"{_col(ci)}{ri}") for ci, v in enumerate(row))
        xml_rows.append(f'<row r="{ri}">{cells}</row>')

    cols = "".join(
        f'<col min="{i + 1}" max="{i + 1}" width="{max(12.0, min(40.0, len(_esc(h)) * 1.6 + 6)):.1f}" customWidth="1"/>'
        for i, h in enumerate(headers_ar))

    sheet_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetViews><sheetView rightToLeft="1" workbookViewId="0">'
        '<pane ySplit="2" topLeftCell="A3" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
        '<sheetFormatPr defaultRowHeight="17"/>'
        f'<cols>{cols}</cols>'
        f'<sheetData>{"".join(xml_rows)}</sheetData>'
        '</worksheet>'
    )
    name = _sheet_name(sheet)
    content_types = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>'
    )
    root_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>'
    )
    workbook = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        f'<sheets><sheet name="{_esc(name)}" sheetId="1" r:id="rId1"/></sheets></workbook>'
    )
    wb_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>'
    )
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", content_types)
        z.writestr("_rels/.rels", root_rels)
        z.writestr("xl/workbook.xml", workbook)
        z.writestr("xl/_rels/workbook.xml.rels", wb_rels)
        z.writestr("xl/styles.xml", STYLES)
        z.writestr("xl/worksheets/sheet1.xml", sheet_xml)
    return buf.getvalue()


# ======================================================================
# Template headers (when the official files exist)
# ======================================================================
def template_headers(return_key: str) -> Optional[tuple[str, list[str], list[str]]]:
    """(sheet_name, row1, row2) from the official template, or None.

    openpyxl is an optional dependency: the export falls back to the mapping
    tables when it (or the template file) is missing, so the feature never
    dead-ends on a missing package.
    """
    csv_path = TEMPLATE_DIR / TEMPLATE_CSV[return_key]
    if csv_path.exists():
        import csv
        try:
            with csv_path.open(encoding="utf-8-sig", newline="") as fh:
                reader = csv.reader(fh)
                row1 = next(reader, [])
                row2 = next(reader, [])
        except (OSError, UnicodeDecodeError):
            row1, row2 = [], []
        if row1 and row2:
            return "ورقة1", row1, row2

    file_name, sheet = TEMPLATE_FILES[return_key]
    path = TEMPLATE_DIR / file_name
    if not path.exists():
        return None
    try:
        import openpyxl  # type: ignore
    except ImportError:
        return None
    wb = openpyxl.load_workbook(path, read_only=True, data_only=True)
    ws = wb[sheet] if sheet in wb.sheetnames else wb[wb.sheetnames[0]]
    row1 = [("" if c is None else str(c)) for c in next(ws.iter_rows(min_row=1, max_row=1, values_only=True))]
    row2 = [("" if c is None else str(c)) for c in next(ws.iter_rows(min_row=2, max_row=2, values_only=True))]
    wb.close()
    return ws.title, row1, row2


# ======================================================================
# Row builders
# ======================================================================
def _payroll_rows(db: Session, preview: dict, fill_computed: bool) -> list[list[Any]]:
    rows: list[list[Any]] = []
    settings = preview.get("settings") or {}
    exemption = _money_or_zero(settings.get("personal_exemption"))
    for entry in preview["rows"]:
        emp = entry["employee"]
        line = entry["line"]
        by_column: dict[str, Decimal] = {}
        for item in entry["items"]:
            if item.column_code:
                by_column[item.column_code] = by_column.get(item.column_code, Decimal("0.00")) + money(item.amount)
        out: list[Any] = []
        for _code, _label, key in PAYROLL_COLUMNS:
            if key is None:
                out.append("")
            elif key.startswith("employee."):
                out.append(getattr(emp, key.split(".", 1)[1], ""))
            elif key == "line.days_worked":
                out.append(line.days_worked)
            elif key == "line.gross":
                out.append(money(line.gross))
            elif key.startswith("items."):
                out.append(money(by_column.get(key.split(".", 1)[1], Decimal("0.00"))))
            else:
                out.append("")
        if fill_computed:
            # الأعمدة المحسوبة: الفترية (W, X, AZ, BA, BB, BC, BO, BP, BV, CC,
            # CP, CQ) والسنوية (BF, BQ, BR, BU).
            #   BP = صافي دخل الفترة = AZ − BO (بعد التأمينات والمبالغ المعفاة،
            #        وقبل الإعفاء الشخصي لأنه بند سنوي).
            #   BQ = الوعاء السنوي = BP × 12، و BF = الإعفاء الشخصي السنوي،
            #   BR/BU = الضريبة السنوية المستحقة، BV = نصيب الفترة.
            non_insurable = money(sum(
                (money(i.amount) for i in entry["items"]
                 if (i.kind or "earning") == "earning" and not i.insurable),
                Decimal("0.00")))
            exempt = money(sum(
                (money(i.amount) for i in entry["items"]
                 if (i.kind or "earning") == "earning" and not i.taxable),
                Decimal("0.00")))
            deductions = money(line.employee_si + line.uhi_employee + exempt)
            annual_tax = _annual_tax_of(line)
            treatment = (getattr(emp, "tax_treatment_code", None) or "01")

            def put(code: str, value) -> None:
                idx = next(i for i, (c, _l, _k) in enumerate(PAYROLL_COLUMNS) if c == code)
                out[idx] = value

            put("A", len(rows) + 1)
            put("W", non_insurable)
            put("X", money(line.insurable_wage))
            put("AZ", money(line.gross))
            put("BA", money(line.employee_si))
            put("BB", money(line.uhi_employee))
            put("BC", exempt)
            put("BF", exemption)
            put("BO", deductions)
            put("BP", money(line.gross - deductions))
            put("BQ", money((line.gross - deductions) * Decimal("12")))
            if treatment == "01":
                # العمالة الأصلية فقط — الضريبة القطعية (معاملة 02/03) لها
                # أعمدتها BS/BT ومش داخلة في BR.
                put("BR", annual_tax)
                put("BU", annual_tax)
            put("BV", money(line.tax))
            put("CC", money(line.net_pay))
            put("CP", money(line.employer_si))
            put("CQ", money(line.uhi_employer))
        rows.append(out)
    return rows


def _money_or_zero(value: Any) -> Decimal:
    try:
        return money(Decimal(str(value)))
    except (ArithmeticError, TypeError, ValueError):
        return money(0)


def _annual_tax_of(line) -> Decimal:
    """الضريبة السنوية المحسوبة على السطر — محفوظة في breakdown."""
    import json
    raw = getattr(line, "breakdown", None)
    if not raw:
        return money(0)
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return money(0)
    return _money_or_zero(data.get("annual_tax"))


def _wht_rows(preview: dict, fill_computed: bool) -> list[list[Any]]:
    rows = []
    for index, row in enumerate(preview["rows"], start=1):
        row = list(row)
        if fill_computed:
            # العمود A (المسلسل) فاضي في المعاينة لأن البوابة بترقّم الصفوف،
            # فبنعبّيه هنا برقم الصف (البند 20-4).
            row[0] = index
        else:
            # A, F, G, M, N, O stay empty — the portal fills them.
            row[0] = ""
            row[5] = ""
            row[6] = ""
            row[12] = ""
            row[13] = ""
            row[14] = ""
        rows.append(row)
    return rows


# ======================================================================
# Public export
# ======================================================================
def preview_for(db: Session, company_id: int, period: str, return_key: str) -> dict:
    if return_key == "vat-sales":
        return vat_preview(db, company_id, period, "vat-sales")
    if return_key == "vat-purchases":
        return vat_preview(db, company_id, period, "vat-purchases")
    if return_key == "wht-41":
        return wht_preview(db, company_id, period)
    if return_key == "payroll":
        return payroll_preview(db, company_id, period)
    raise TaxExportError("نوع إقرار غير معروف.")


def _return_table(db: Session, preview: dict, return_key: str, *,
                  fill_computed: bool = True):
    """(headers, codes, rows) بنفس ترتيب أعمدة المصلحة — يستخدمه Excel وCSV وPDF."""
    columns = preview["columns"]
    headers_ar = [c["label"] for c in columns]
    codes = [c["code"] for c in columns]
    if return_key == "payroll":
        # The internal codes (A..CT) stay for the DB/UI; the file needs the
        # ETA field codes of the official payroll template.
        codes = [""] * len(codes)
        for i in range(min(len(codes), len(PAYROLL_EXPORT_CODES))):
            codes[i] = PAYROLL_EXPORT_CODES[i]

    if return_key == "payroll":
        rows = _payroll_rows(db, preview, fill_computed)
    elif return_key == "wht-41":
        rows = _wht_rows(preview, fill_computed)
    else:
        rows = [list(r) for r in preview["rows"]]

    tpl = template_headers(return_key)
    if tpl is not None:
        _sheet, tpl_row1, tpl_row2 = tpl
        n = max(len(rows[0]) if rows else 0, len(codes))
        headers_ar = (tpl_row1 + [""] * n)[:n]
        codes = (tpl_row2 + [""] * n)[:n]
    return headers_ar, codes, rows


def _export_preview(db: Session, company_id: int, period: str, return_key: str) -> dict:
    """المعاينة مع رفض التصدير لو فيه خطأ مانع أو الفترة مقفولة."""
    preview = preview_for(db, company_id, period, return_key)
    if preview["blocking"]:
        raise TaxExportError(
            f"في {preview['blocking']} خطأ مانع — صلحه قبل التصدير.")
    if is_locked(db, company_id, return_key, period):
        raise TaxExportError("الفترة مقفولة بعد التقديم.")
    return preview


def _csv_cell(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, Decimal):
        return f"{value:.2f}"
    return str(value)


TOTAL_LABELS = (
    ("rows", "عدد الصفوف"), ("gross", "القيمة"), ("net", "الصافي"),
    ("tax", "الضريبة"), ("withheld", "المخصوم"),
)


def build_return_csv(db: Session, company_id: int, period: str, return_key: str,
                     *, fill_computed: bool = True) -> tuple[str, bytes]:
    """CSV بترميز UTF-8 مع BOM — إكسل بيفتح العربي صح من غير أي إعداد."""
    import csv

    preview = _export_preview(db, company_id, period, return_key)
    headers_ar, _codes, rows = _return_table(
        db, preview, return_key, fill_computed=fill_computed)

    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\r\n")
    writer.writerow(headers_ar)
    # نموذج المصلحة سطرين رأس: عناوين الأعمدة (صف 1) وأكواد الحقول (صف 2).
    # الـCSV لازم يطابق القالب الرسمي سطرًا بسطر — لكل الإقرارات الأربعة،
    # مش المرتبات بس.
    _h, codes, _r = _return_table(db, preview, return_key,
                                  fill_computed=fill_computed)
    writer.writerow(codes)
    for row in rows:
        writer.writerow([_csv_cell(v) for v in row])
    content = ("\ufeff" + buf.getvalue()).encode("utf-8")

    file_name = f"{return_key}-{period}.csv"
    totals = preview["totals"]
    db.add(TaxReturnExport(
        company_id=company_id, return_key=return_key, period=period,
        file_name=file_name, row_count=int(totals.get("rows", len(rows))),
        total_net=money(totals.get("net", totals.get("gross", 0)) or 0),
        total_tax=money(totals.get("tax", totals.get("withheld", 0)) or 0),
        fill_computed=fill_computed, content=content,
    ))
    db.flush()
    return file_name, content


def build_return_pdf(db: Session, company_id: int, period: str, return_key: str,
                     *, fill_computed: bool = True) -> tuple[str, bytes]:
    """نسخة PDF للطباعة/الأرشفة من نفس صفوف الإقرار وأعمدته."""
    from app.accounting.pdf import build_report_pdf

    preview = _export_preview(db, company_id, period, return_key)
    headers_ar, _codes, rows = _return_table(
        db, preview, return_key, fill_computed=fill_computed)
    totals = preview["totals"]
    totals_rows = [
        (label, totals[key]) for key, label in TOTAL_LABELS if totals.get(key) is not None
    ]
    content = build_report_pdf(
        RETURN_LABELS[return_key], f"فترة {period}", headers_ar, rows, totals_rows)
    file_name = f"{return_key}-{period}.pdf"
    db.add(TaxReturnExport(
        company_id=company_id, return_key=return_key, period=period,
        file_name=file_name, row_count=int(totals.get("rows", len(rows))),
        total_net=money(totals.get("net", totals.get("gross", 0)) or 0),
        total_tax=money(totals.get("tax", totals.get("withheld", 0)) or 0),
        fill_computed=fill_computed, content=content,
    ))
    db.flush()
    return file_name, content


def build_return_xlsx(db: Session, company_id: int, period: str, return_key: str,
                      *, fill_computed: bool = True) -> tuple[str, bytes, dict]:
    """(file_name, xlsx bytes, preview) — refuses blocked or locked returns."""
    preview = _export_preview(db, company_id, period, return_key)
    headers_ar, codes, rows = _return_table(
        db, preview, return_key, fill_computed=fill_computed)
    sheet = RETURN_LABELS[return_key]
    tpl = template_headers(return_key)
    if tpl is not None:
        sheet = tpl[0]

    content = build_xlsx(sheet, headers_ar, codes, rows)
    file_name = f"{return_key}-{period}.xlsx"
    totals = preview["totals"]
    record = TaxReturnExport(
        company_id=company_id, return_key=return_key, period=period,
        file_name=file_name, row_count=int(totals.get("rows", len(rows))),
        total_net=money(totals.get("net", totals.get("gross", 0)) or 0),
        total_tax=money(totals.get("tax", totals.get("withheld", 0)) or 0),
        fill_computed=fill_computed, content=content,
    )
    db.add(record)
    db.flush()
    return file_name, content, preview
