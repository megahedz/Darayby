"""
Tax-return preview + validation (FEATURE_TAX_RETURNS_PAYROLL.md §2).

Everything is generated from the app's own data — no typed reports:

  * VAT sales / purchases  → posted invoices and their lines,
  * Form 41                → `wht_deductions` rows for the month,
  * payroll return         → the approved payroll run of the month.

Each preview returns the rows exactly as they will be exported, a validation
panel (blocking `error` vs amber `warning`), totals and a reconciliation line
against the ledger. Exports are refused while a blocking error exists.
"""
from __future__ import annotations

from datetime import date
from decimal import Decimal
from typing import Optional

from sqlalchemy import func, or_
from sqlalchemy.orm import Session

from app.models.documents import (
    DocumentStatus, PurchaseInvoice, PurchaseInvoiceItem, SalesInvoice,
    SalesInvoiceItem,
)
from app.models.parties import Customer, Supplier
from app.models.tax import TaxPeriodLock, WhtDeduction
from app.models.accounts import Account
from app.models.journal import JournalEntry, JournalEntryLine
from app.models.payroll import Employee, PayrollLine, PayrollRun
from app.accounting.erp_posting import money
from app.accounting.payroll import parse_period

RETURN_KEYS = ("vat-sales", "vat-purchases", "wht-41", "payroll")

RETURN_LABELS = {
    "vat-sales": "ضريبة القيمة المضافة — المبيعات",
    "vat-purchases": "ضريبة القيمة المضافة — المشتريات",
    "wht-41": "نموذج 41 — خصم وإضافة",
    "payroll": "إقرار المرتبات — القطاع الخاص",
}


class TaxReturnError(ValueError):
    """Blocking condition the caller must fix before exporting."""


# Thresholds (configurable — ask before filing, see the spec's open point 5).
def _setting(db: Session, company_id: int, key: str, default: Decimal) -> Decimal:
    from app.models.misc import AppSetting
    row = (
        db.query(AppSetting)
        .filter(AppSetting.company_id == company_id, AppSetting.key == key)
        .one_or_none()
    )
    if row is None or row.value in (None, ""):
        return default
    try:
        return Decimal(str(row.value))
    except Exception:
        return default


def national_id_thresholds(db: Session, company_id: int) -> tuple[Decimal, Decimal]:
    """(local consumer, foreign individual) — ID required when net >= threshold."""
    return (
        _setting(db, company_id, "tax.consumer_id_threshold", Decimal("50000")),
        _setting(db, company_id, "tax.foreign_id_threshold", Decimal("5000")),
    )


def period_bounds(period: str) -> tuple[date, date]:
    year, month = parse_period(period)
    start = date(year, month, 1)
    end = date(year + (1 if month == 12 else 0), 1 if month == 12 else month + 1, 1)
    return start, end


LEGACY_CODES = {
    "VAT_OUTPUT": "2150",
    "VAT_INPUT": "1350",
    "WHT_PAYABLE": "2160",
    "WHT_RECEIVABLE": "1360",
    "CASH": "1100",
    "BANK": "1200",
    "AR_CONTROL": "1300",
    "AP_CONTROL": "2100",
}


def role_movement(db: Session, company_id: int, role: str,
                  start: date, end: date) -> tuple[Decimal, Decimal]:
    """(debit, credit) movement of the account carrying `role` in [start, end).

    Older postings (the legacy 4-digit engine) still hit the old accounts, so
    the legacy code for the same role is included — reconciliation must not
    pretend those entries do not exist.
    """
    legacy = LEGACY_CODES.get(role)
    filters = [Account.system_role == role]
    if legacy:
        filters.append(Account.code == legacy)
    row = (
        db.query(func.coalesce(func.sum(JournalEntryLine.debit), 0),
                 func.coalesce(func.sum(JournalEntryLine.credit), 0))
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .join(Account, Account.id == JournalEntryLine.account_id)
        .filter(
            JournalEntry.company_id == company_id,
            Account.company_id == company_id,
            JournalEntry.entry_date >= start,
            JournalEntry.entry_date < end,
        )
        .filter(or_(*filters))
        .one()
    )
    return money(row[0]), money(row[1])


# ----------------------------------------------------------------------
# Columns (row 1 = Arabic header, row 2 = ETA field code)
# ----------------------------------------------------------------------
VAT_SALES_COLUMNS = [
    ("DOC_TYP_S", "نوع المستند"),
    ("TAX_TYP", "نوع الضريبة"),
    ("TYP_SCH", "نوع الجدول"),
    ("INVNUM", "رقم الفاتورة"),
    ("CUST_NAME", "اسم العميل"),
    ("CUST_REG_NO", "الرقم الضريبي للعميل"),
    ("CUST_FILE_NO", "رقم الملف الضريبي"),
    ("ADDRESS", "العنوان"),
    ("ID", "الرقم القومي / جواز السفر"),
    ("PHONE", "رقم الهاتف"),
    ("DOC_TIN_NUM", "تاريخ المستند"),
    ("PROD_NAME", "اسم المنتج"),
    ("PROD_CODE", "كود المنتج"),
    ("STAT_TYPE_S", "نوع البيان"),
    ("COMM_TYPE_S", "نوع السلعة"),
    ("PMU", "وحدة القياس"),
    ("UNITP", "سعر الوحدة"),
    ("TAX_CAT", "فئة الضريبة"),
    ("QOP", "الكمية"),
    ("TAMMOUNT", "الإجمالي قبل الخصم"),
    ("DISC", "الخصم"),
    ("NET_AMM", "الصافي"),
    ("TAX_VAL", "قيمة الضريبة"),
    ("TOTAL", "الإجمالي"),
]

VAT_PURCHASES_COLUMNS = [
    ("DOC_TYP_P", "نوع المستند"),
    ("TAX_TYP", "نوع الضريبة"),
    ("TYP_SCH", "نوع الجدول"),
    ("INVNUM", "رقم الفاتورة"),
    ("SHEP_NAME", "اسم المورد"),
    ("SHEP_REG_NO", "الرقم الضريبي للمورد"),
    ("SHEP_FILE_NO", "رقم الملف الضريبي"),
    ("ADDRESS", "العنوان"),
    ("ID", "الرقم القومي / جواز السفر"),
    ("PHONE", "رقم الهاتف"),
    ("DOC_TIN_NUM", "تاريخ المستند"),
    ("PROD_NAME", "اسم المنتج"),
    ("PROD_CODE", "كود المنتج"),
    ("STAT_TYPE_P", "نوع البيان"),
    ("COMM_TYPE_P", "نوع السلعة"),
    ("PMU", "وحدة القياس"),
    ("UNITP", "سعر الوحدة"),
    ("TAX_CAT", "فئة الضريبة"),
    ("QOP", "الكمية"),
    ("TAMMOUNT", "الإجمالي قبل الخصم"),
    ("DISC", "الخصم"),
    ("NET_AMM", "الصافي"),
    ("TAX_VAL", "قيمة الضريبة"),
    ("TOTAL", "الإجمالي"),
]

WHT41_COLUMNS = [
    ("SERIAL", "المسلسل"),
    ("TAX_REGI_NUM", "الرقم الضريبي للممول"),
    ("NATI_ID", "الرقم القومي"),
    ("TAXPAYEY_NAM", "اسم الممول"),
    ("TAXPAY_ADDR", "عنوان الممول"),
    ("TAX_OFF", "مكتب الضرائب"),
    ("COD_OFF", "كود المكتب"),
    ("TRNS_DAT", "تاريخ المعاملة"),
    ("TRNS_TYP", "طبيعة المعاملة"),
    ("TRNS_VAL", "قيمة المعاملة"),
    ("DED_TYPE", "نوع الخصم"),
    ("DED_AMNT", "تاريخ الخصم"),
    ("TRNS_NET_VAL", "صافي المعاملة"),
    ("DED_PRCT", "نسبة الخصم"),
    ("WTHLD_AMT", "المبلغ المخصوم"),
]

_SALES_DOC_TYPES = {1, 2, 3, 5, 6, 7, 8}
_PURCHASE_DOC_TYPES = {1, 2, 3, 4}


def _fmt_date(d: Optional[date]) -> str:
    return d.strftime("%d.%m.%Y") if d else ""


def _as_text(v) -> str:
    if v is None:
        return ""
    return str(v)


# ----------------------------------------------------------------------
# Helpers shared by preview and export
# ----------------------------------------------------------------------
def _error(message: str, **ref) -> dict:
    return {"level": "error", "message": message, **ref}


def _warning(message: str, **ref) -> dict:
    return {"level": "warning", "message": message, **ref}


def _party_fields(p, thresholds) -> tuple[str, str, str, str, str]:
    """(reg_no, file_no, address, national_id, phone) for a customer/supplier."""
    if p is None:
        return "", "", "", "", ""
    return (
        _as_text(p.tax_reg_no or p.tax_id),
        _as_text(p.tax_file_no),
        _as_text(p.address),
        _as_text(p.national_id_or_passport),
        _as_text(p.phone),
    )


def _valid_reg_no(value: str) -> bool:
    return len(value) == 9 and value.isdigit()


# ----------------------------------------------------------------------
# VAT sales / purchases
# ----------------------------------------------------------------------
def vat_preview(db: Session, company_id: int, period: str, kind: str) -> dict:
    start, end = period_bounds(period)
    is_sales = kind == "vat-sales"
    columns = VAT_SALES_COLUMNS if is_sales else VAT_PURCHASES_COLUMNS
    model = SalesInvoice if is_sales else PurchaseInvoice
    party_attr = "customer" if is_sales else "supplier"

    invoices = (
        db.query(model)
        .filter(
            model.company_id == company_id,
            model.status == DocumentStatus.CONFIRMED,
            model.invoice_date >= start,
            model.invoice_date < end,
        )
        .order_by(model.invoice_date, model.id)
        .all()
    )

    # The models carry foreign keys, not ORM relationships — load parties and
    # lines in two bulk queries instead of one query per invoice (no N+1).
    invoice_ids = [inv.id for inv in invoices]
    item_model = SalesInvoiceItem if is_sales else PurchaseInvoiceItem
    item_fk = "sales_invoice_id" if is_sales else "purchase_invoice_id"
    items_by_invoice: dict[int, list] = {}
    if invoice_ids:
        for item in (
            db.query(item_model)
            .filter(getattr(item_model, item_fk).in_(invoice_ids))
            .order_by(item_model.id)
            .all()
        ):
            items_by_invoice.setdefault(getattr(item, item_fk), []).append(item)
    party_model = Customer if is_sales else Supplier
    party_ids = {getattr(inv, "customer_id" if is_sales else "supplier_id", None)
                 for inv in invoices}
    party_ids.discard(None)
    parties = {
        p.id: p for p in db.query(party_model)
        .filter(party_model.company_id == company_id, party_model.id.in_(party_ids or [-1]))
        .all()
    } if party_ids else {}

    thresholds = national_id_thresholds(db, company_id)
    local_threshold, foreign_threshold = thresholds
    errors: list[dict] = []
    warnings: list[dict] = []
    rows: list[list] = []
    total_net = Decimal("0.00")
    total_tax = Decimal("0.00")

    for inv in invoices:
        party = parties.get(getattr(inv, "customer_id" if is_sales else "supplier_id", None))
        reg_no, file_no, address, national_id, phone = _party_fields(party, thresholds)
        doc_type = inv.tax_doc_type or 1
        tax_type = inv.tax_type or 1
        schedule = inv.schedule_type or 0
        statement = inv.statement_type or (3 if is_sales else 1)

        allowed = _SALES_DOC_TYPES if is_sales else _PURCHASE_DOC_TYPES
        if doc_type not in allowed:
            errors.append(_error(
                f"فاتورة {inv.invoice_number}: نوع المستند {doc_type} غير مسموح.",
                document_id=inv.id, kind="invoice"))
        if not is_sales and tax_type != 1:
            errors.append(_error(
                f"فاتورة {inv.invoice_number}: نوع الضريبة في المشتريات لازم يكون 1 (سلع عامة).",
                document_id=inv.id, kind="invoice"))
        if not is_sales and schedule != 0:
            errors.append(_error(
                f"فاتورة {inv.invoice_number}: نوع الجدول في المشتريات لازم يكون 0.",
                document_id=inv.id, kind="invoice"))
        if not _valid_reg_no(reg_no) and doc_type == 1:
            errors.append(_error(
                f"فاتورة {inv.invoice_number}: الرقم الضريبي للطرف مطلوب 9 أرقام.",
                document_id=inv.id, kind="party",
                party_id=getattr(party, "id", None)))
        if not address:
            warnings.append(_warning(
                f"فاتورة {inv.invoice_number}: عنوان الطرف فاضي.",
                document_id=inv.id, kind="party",
                party_id=getattr(party, "id", None)))

        items = items_by_invoice.get(inv.id, [])
        if not items:
            errors.append(_error(
                f"فاتورة {inv.invoice_number}: مفيش أصناف.",
                document_id=inv.id, kind="invoice"))
        for item in items:
            qty = Decimal(item.quantity or 0)
            unit = Decimal(getattr(item, "unit_price", None) or getattr(item, "unit_cost", None) or 0)
            gross = money(qty * unit)
            discount = money(getattr(item, "discount", None) or getattr(item, "discount_amount", None) or 0)
            net = money(gross - discount)
            rate = Decimal(getattr(item, "tax_rate", None) or 0)
            tax = money(net * rate / Decimal("100"))
            total = money(net + tax)
            total_net += net
            total_tax += tax

            if qty <= 0:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: كمية غير صحيحة في «{item.description or 'صنف'}».",
                    document_id=inv.id, item_id=item.id, kind="line"))
            if unit <= 0:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: سعر الوحدة لازم يكون أكبر من صفر.",
                    document_id=inv.id, item_id=item.id, kind="line"))
            if discount < 0:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: الخصم لا يكون سالبًا.",
                    document_id=inv.id, item_id=item.id, kind="line"))
            if not item.commodity_type_code:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: نوع السلعة مطلوب في «{item.description or 'صنف'}».",
                    document_id=inv.id, item_id=item.id, kind="line"))
            if is_sales and doc_type == 5 and not national_id and net >= local_threshold:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: الرقم القومي مطلوب (مستهلك نهائي بأكثر من {local_threshold}).",
                    document_id=inv.id, kind="party", party_id=getattr(party, "id", None)))
            if is_sales and doc_type == 7 and not national_id and net >= foreign_threshold:
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: رقم الجواز مطلوب (مستهلك أجنبي بأكثر من {foreign_threshold}).",
                    document_id=inv.id, kind="party", party_id=getattr(party, "id", None)))
            if is_sales and statement == 5 and doc_type not in (2, 3):
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: «تسويات» مسموحة فقط مع إشعار إضافة/خصم.",
                    document_id=inv.id, kind="invoice"))
            if statement not in ((3, 4, 5) if is_sales else (1, 2, 5)):
                errors.append(_error(
                    f"فاتورة {inv.invoice_number}: نوع البيان غير صحيح.",
                    document_id=inv.id, kind="invoice"))

            row = [
                doc_type, tax_type, schedule, inv.invoice_number,
                getattr(party, "name", "") or "",
                reg_no, file_no, address, national_id, phone,
                _fmt_date(inv.invoice_date),
                item.description or "", item.product_code or "",
                getattr(item, "statement_type", None) or statement,
                item.commodity_type_code or "",
                item.unit_of_measure or "",
                money(unit), rate, qty, gross, discount, net, tax, total,
            ]
            rows.append(row)

    ledger_role = "VAT_OUTPUT" if is_sales else "VAT_INPUT"
    debit, credit = role_movement(db, company_id, ledger_role, start, end)
    ledger_vat = money(credit - debit) if is_sales else money(debit - credit)
    difference = money(total_tax - ledger_vat)
    if difference != 0:
        warnings.append(_warning(
            f"فرق بين الضريبة في الملف ({total_tax}) والرصيد في الدفاتر ({ledger_vat}): {difference}.",
            kind="reconciliation"))

    return {
        "return_key": kind,
        "label": RETURN_LABELS[kind],
        "period": period,
        "columns": [{"code": c, "label": lbl} for c, lbl in columns],
        "rows": rows,
        "validations": errors + warnings,
        "blocking": len(errors),
        "totals": {
            "rows": len(rows),
            "net": money(total_net),
            "tax": money(total_tax),
            "ledger_vat": ledger_vat,
            "difference": difference,
        },
        "locked": is_locked(db, company_id, kind, period),
    }


# ----------------------------------------------------------------------
# Form 41
# ----------------------------------------------------------------------
def _sync_wht_deductions(db: Session, company_id: int, period: str) -> None:
    """Materialise Form-41 rows from purchase invoices that withheld tax.

    Kept idempotent by `uq_wht_source_per_company`. Existing rows are left
    untouched so a code the user picked in the UI is never overwritten.
    """
    start, end = period_bounds(period)
    invoices = (
        db.query(PurchaseInvoice)
        .filter(
            PurchaseInvoice.company_id == company_id,
            PurchaseInvoice.invoice_date >= start,
            PurchaseInvoice.invoice_date < end,
            PurchaseInvoice.withholding_amount > 0,
            PurchaseInvoice.status == DocumentStatus.CONFIRMED,
        )
        .all()
    )
    suppliers = {
        s.id: s for s in db.query(Supplier)
        .filter(Supplier.company_id == company_id)
        .all()
    }
    for inv in invoices:
        exists = (
            db.query(WhtDeduction)
            .filter(WhtDeduction.company_id == company_id,
                    WhtDeduction.source_document_id == inv.id)
            .one_or_none()
        )
        if exists is not None:
            continue
        supplier = suppliers.get(inv.supplier_id)
        base = money(Decimal(inv.subtotal or 0))
        db.add(WhtDeduction(
            company_id=company_id,
            party_id=getattr(supplier, "id", None),
            payee_tax_reg_no=_as_text(getattr(supplier, "tax_reg_no", None) or getattr(supplier, "tax_id", None)),
            payee_national_id=_as_text(getattr(supplier, "national_id_or_passport", None)),
            payee_name=_as_text(getattr(supplier, "name", None)),
            payee_address=_as_text(getattr(supplier, "address", None)),
            transaction_date=inv.invoice_date,
            transaction_nature_code=inv.wht_nature_code,
            gross_amount=base,
            deduction_type_code=inv.wht_deduction_type_code,
            rate_pct=money(Decimal(inv.withholding_rate or 0)),
            withheld_amount=money(Decimal(inv.withholding_amount or 0)),
            source_document_id=inv.id,
            journal_entry_id=inv.journal_entry_id,
            period=period,
            status="draft",
        ))
    db.flush()


def wht_preview(db: Session, company_id: int, period: str) -> dict:
    _sync_wht_deductions(db, company_id, period)
    start, end = period_bounds(period)
    rows_db = (
        db.query(WhtDeduction)
        .filter(WhtDeduction.company_id == company_id, WhtDeduction.period == period)
        .order_by(WhtDeduction.transaction_date, WhtDeduction.id)
        .all()
    )
    errors: list[dict] = []
    warnings: list[dict] = []
    rows: list[list] = []
    total_gross = Decimal("0.00")
    total_withheld = Decimal("0.00")
    by_rate: dict[str, Decimal] = {}

    for d in rows_db:
        if not d.payee_tax_reg_no and not d.payee_national_id:
            errors.append(_error(
                f"سطر {d.id}: الرقم الضريبي أو الرقم القومي للممول مطلوب.",
                wht_id=d.id, kind="wht"))
        if d.payee_tax_reg_no and not _valid_reg_no(d.payee_tax_reg_no):
            errors.append(_error(
                f"سطر {d.id}: الرقم الضريبي لازم يكون 9 أرقام.",
                wht_id=d.id, kind="wht"))
        if not d.transaction_nature_code:
            errors.append(_error(
                f"سطر {d.id}: طبيعة المعاملة (1–20) مطلوبة.",
                wht_id=d.id, kind="wht"))
        if not d.deduction_type_code:
            errors.append(_error(
                f"سطر {d.id}: نوع الخصم (1–6) مطلوب.",
                wht_id=d.id, kind="wht"))
        manual = d.gross_amount and abs(
            money(d.gross_amount * d.rate_pct / Decimal("100")) - money(d.withheld_amount)) > Decimal("0.01")
        if manual:
            warnings.append(_warning(
                f"سطر {d.id}: المبلغ المخصوم لا يساوي النسبة × القيمة.",
                wht_id=d.id, kind="wht"))

        total_gross += money(d.gross_amount)
        total_withheld += money(d.withheld_amount)
        key = f"{money(d.rate_pct)}%"
        by_rate[key] = by_rate.get(key, Decimal("0.00")) + money(d.withheld_amount)

        rows.append([
            "",                      # A SERIAL — the portal fills it
            d.payee_tax_reg_no or "",
            "" if d.payee_tax_reg_no else (d.payee_national_id or ""),
            "" if d.payee_tax_reg_no else (d.payee_name or ""),
            "" if d.payee_tax_reg_no else (d.payee_address or ""),
            d.tax_office_name or "",
            d.tax_office_code or "",
            _fmt_date(d.transaction_date),
            d.transaction_nature_code or "",
            money(d.gross_amount),
            d.deduction_type_code or "",
            _fmt_date(d.deducted_date),
            money(d.gross_amount) - money(d.withheld_amount),  # M net
            money(d.rate_pct),                                 # N rate
            money(d.withheld_amount),                          # O withheld
        ])

    debit, credit = role_movement(db, company_id, "WHT_PAYABLE", start, end)
    ledger_withheld = money(credit - debit)
    difference = money(total_withheld - ledger_withheld)
    if difference != 0:
        warnings.append(_warning(
            f"فرق بين المخصوم في الملف ({total_withheld}) ورصيد 2160 في الدفاتر ({ledger_withheld}): {difference}.",
            kind="reconciliation"))

    return {
        "return_key": "wht-41",
        "label": RETURN_LABELS["wht-41"],
        "period": period,
        "columns": [{"code": c, "label": lbl} for c, lbl in WHT41_COLUMNS],
        "rows": rows,
        "validations": errors + warnings,
        "blocking": len(errors),
        "totals": {
            "rows": len(rows),
            "gross": money(total_gross),
            "withheld": money(total_withheld),
            "ledger_withheld": ledger_withheld,
            "difference": difference,
            "by_rate": {k: money(v) for k, v in sorted(by_rate.items())},
        },
        "locked": is_locked(db, company_id, "wht-41", period),
    }


# ----------------------------------------------------------------------
# Payroll return
# ----------------------------------------------------------------------
def payroll_preview(db: Session, company_id: int, period: str) -> dict:
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.company_id == company_id, PayrollRun.period == period)
        .one_or_none()
    )
    errors: list[dict] = []
    warnings: list[dict] = []
    rows: list[dict] = []

    if run is None:
        errors.append(_error("مفيش كشف مرتبات لهذا الشهر.", kind="payroll"))
    elif run.status == "draft":
        errors.append(_error("كشف المرتبات لسه مسودة — اعتمده قبل التصدير.", kind="payroll", run_id=run.id))

    if run is not None:
        lines = (
            db.query(PayrollLine)
            .filter(PayrollLine.run_id == run.id)
            .order_by(PayrollLine.id)
            .all()
        )
        employees = {
            e.id: e for e in db.query(Employee)
            .filter(Employee.company_id == company_id,
                    Employee.id.in_([l.employee_id for l in lines] or [-1]))
            .all()
        }
        for line in lines:
            emp = employees.get(line.employee_id)
            if emp is None:
                errors.append(_error("سطر مرتبات لموظف غير موجود.", kind="payroll", line_id=line.id))
                continue
            if (emp.nationality_code or "01") in ("01", "03", "05") and not (
                    emp.national_id and len(emp.national_id) == 14 and emp.national_id.isdigit()):
                warnings.append(_warning(
                    f"{emp.full_name}: الرقم القومي لازم يكون 14 رقمًا.", kind="payroll", employee_id=emp.id))
            if not emp.insurance_no:
                warnings.append(_warning(
                    f"{emp.full_name}: رقم التأميني فاضي.", kind="payroll", employee_id=emp.id))
            rows.append({
                "line_id": line.id,
                "employee": emp,
                "line": line,
                "items": sorted(line.items, key=lambda i: (i.id or 0)),
            })

    tax_total = money(sum((r["line"].tax for r in rows), Decimal("0.00")))
    si_employee = money(sum((r["line"].employee_si for r in rows), Decimal("0.00")))
    si_employer = money(sum((r["line"].employer_si for r in rows), Decimal("0.00")))
    net_total = money(sum((r["line"].net_pay for r in rows), Decimal("0.00")))
    start, end = period_bounds(period)
    debit_tax, credit_tax = role_movement(db, company_id, "PAYROLL_TAX_PAYABLE", start, end)
    ledger_tax = money(credit_tax - debit_tax)
    if rows and money(tax_total - ledger_tax) != 0:
        warnings.append(_warning(
            f"فرق بين ضريبة المرتبات في الكشف ({tax_total}) ورصيد 213020 ({ledger_tax}).",
            kind="reconciliation"))

    return {
        "return_key": "payroll",
        "label": RETURN_LABELS["payroll"],
        "period": period,
        "columns": [{"code": c, "label": lbl} for c, lbl, _ in PAYROLL_COLUMNS],
        "rows": rows,
        "validations": errors + warnings,
        "blocking": len(errors),
        "totals": {
            "rows": len(rows),
            "tax": tax_total,
            "si_employee": si_employee,
            "si_employer": si_employer,
            "net": net_total,
            "ledger_tax": ledger_tax,
        },
        "run_id": run.id if run else None,
        "run_status": run.status if run else None,
        "locked": is_locked(db, company_id, "payroll", period),
    }


# ----------------------------------------------------------------------
# Period lock + list of the four returns
# ----------------------------------------------------------------------
def is_locked(db: Session, company_id: int, return_key: str, period: str) -> bool:
    return (
        db.query(TaxPeriodLock)
        .filter(
            TaxPeriodLock.company_id == company_id,
            TaxPeriodLock.return_key == return_key,
            TaxPeriodLock.period == period,
            TaxPeriodLock.status == "submitted",
        )
        .one_or_none()
        is not None
    )


def lock_period(db: Session, company_id: int, return_key: str, period: str,
                user_id: Optional[int]) -> TaxPeriodLock:
    if return_key not in RETURN_KEYS:
        raise TaxReturnError("نوع إقرار غير معروف.")
    lock = (
        db.query(TaxPeriodLock)
        .filter(TaxPeriodLock.company_id == company_id,
                TaxPeriodLock.return_key == return_key,
                TaxPeriodLock.period == period)
        .one_or_none()
    )
    if lock is None:
        lock = TaxPeriodLock(company_id=company_id, return_key=return_key, period=period)
        db.add(lock)
    lock.status = "submitted"
    lock.submitted_by = user_id
    db.flush()
    return lock


def unlock_period(db: Session, company_id: int, return_key: str, period: str,
                  user_id: Optional[int]) -> TaxPeriodLock:
    lock = (
        db.query(TaxPeriodLock)
        .filter(TaxPeriodLock.company_id == company_id,
                TaxPeriodLock.return_key == return_key,
                TaxPeriodLock.period == period)
        .one_or_none()
    )
    if lock is None:
        raise TaxReturnError("الفترة غير مقفولة أصلًا.")
    lock.status = "open"
    lock.unlocked_by = user_id
    db.flush()
    return lock


def ensure_not_locked(db: Session, company_id: int, period: str) -> None:
    """Rules: a submitted period blocks edits to the documents it includes."""
    start, end = period_bounds(period)
    keys = [
        k for k in RETURN_KEYS
        if is_locked(db, company_id, k, period)
    ]
    if keys:
        labels = "، ".join(RETURN_LABELS[k] for k in keys)
        raise TaxReturnError(f"الفترة {period} مقفولة بعد التقديم ({labels}). التصحيح بقيد عكس أو إشعار.")


def returns_status(db: Session, company_id: int, period: str) -> list[dict]:
    """The four cards of the Taxes screen."""
    out: list[dict] = []
    vat_sales = vat_preview(db, company_id, period, "vat-sales")
    vat_purchases = vat_preview(db, company_id, period, "vat-purchases")
    wht = wht_preview(db, company_id, period)
    payroll = payroll_preview(db, company_id, period)
    for preview in (vat_sales, vat_purchases, wht, payroll):
        locked = preview["locked"]
        blocking = preview["blocking"]
        status = "تم التقديم" if locked else ("فيه ملاحظات" if blocking else "جاهز")
        totals = preview["totals"]
        figures = [totals.get("net"), totals.get("tax", totals.get("withheld"))]
        out.append({
            "return_key": preview["return_key"],
            "label": preview["label"],
            "status": status,
            "locked": locked,
            "blocking": blocking,
            "warnings": len([v for v in preview["validations"] if v["level"] == "warning"]),
            "rows": totals.get("rows", 0),
            "figures": [f for f in figures if f is not None],
        })
    return out


# ----------------------------------------------------------------------
# Payroll-return columns (A..CT). `key` is the data field; None = auto.
# ----------------------------------------------------------------------
PAYROLL_COLUMNS: list[tuple[str, str, Optional[str]]] = [
    ("A", "مسلسل النظام", None),
    ("B", "كود الموظف", "employee.code"),
    ("C", "اسم الموظف", "employee.full_name"),
    ("D", "الجنسية ونوع العقد", "employee.nationality_code"),
    ("E", "الرقم القومي", "employee.national_id"),
    ("F", "رقم الجواز", "employee.passport_no"),
    ("G", "رقم الجواز الجديد", "employee.new_passport_no"),
    ("H", "رقم الهاتف", "employee.phone"),
    ("I", "موقف تصريح العمل", "employee.work_permit_status"),
    ("J", "رقم تصريح العمل", "employee.work_permit_no"),
    ("K", "المسمى الوظيفي", "employee.job_title"),
    ("L", "الفرع / الجهة", "employee.branch_name"),
    ("M", "معاملة الضريبة", "employee.tax_treatment_code"),
    ("N", "الرقم الضريبي لصاحب العمل الأصلي", "employee.original_employer_tax_reg_no"),
    ("O", "عدد أيام العمل", "line.days_worked"),
    ("P", "حالة التأمين", "employee.insurance_status_code"),
    ("Q", "الرقم التأميني", "employee.insurance_no"),
    ("R", "تاريخ بداية التأمين", "employee.insurance_start_date"),
    ("S", "قسط الفترة السابقة", "employee.previous_period_instalment"),
    ("T", "تاريخ انتهاء الخدمة", "employee.end_of_service_date"),
    ("U", "تاريخ انتهاء التأمين", "employee.insurance_end_date"),
    ("V", "الأجر الشامل", "line.gross"),
    ("W", "بدلات غير خاضعة للتأمين", None),
    ("X", "أجر الاشتراك التأميني", None),
    ("Y", "موقف التأمين الصحي الشامل", "employee.uhi_status"),
    ("Z", "عدد الزوجات غير العاملات", "employee.non_working_wives"),
    ("AA", "عدد المعالين", "employee.dependents"),
    ("AB", "الأجر الأساسي", "items.AB"),
    ("AC", "مكافآت وحوافز وإضافي", "items.AC"),
    ("AD", "بدلات خاصة معفاة", "items.AD"),
    ("AE", "بدلات خاصة خاضعة", "items.AE"),
    ("AF", "عمولات", "items.AF"),
    ("AG", "نصيب العامل في الأرباح", "items.AG"),
    ("AH", "رسوم الخدمة", "items.AH"),
    ("AI", "إكراميات", "items.AI"),
    ("AJ", "أجور أعضاء مجالس الإدارة", "items.AJ"),
    ("AK", "قيمة رصيد الإجازات", "items.AK"),
    ("AL", "مكافأة نهاية الخدمة الخاضعة", "items.AL"),
    ("AM", "مبالغ قوانين خاصة (جزء معفى)", "items.AM"),
    ("AN", "إضافات خاضعة أخرى", "items.AN"),
    ("AO", "ضريبة يتحملها صاحب العمل", "items.AO"),
    ("AP", "تأمينات يتحملها صاحب العمل", "items.AP"),
    ("AQ", "مدفوعات ربع سنوية خاضعة", "items.AQ"),
    ("AR", "مدفوعات نصف سنوية", "items.AR"),
    ("AS", "مدفوعات سنوية", "items.AS"),
    ("AT", "مزايا سيارة", "items.AT"),
    ("AU", "مزايا محمول", "items.AU"),
    ("AV", "قروض وسلف", "items.AV"),
    ("AW", "تأمين على الحياة (حصة صاحب العمل)", "items.AW"),
    ("AX", "أسهم الشركة", "items.AX"),
    ("AY", "مزايا أخرى", "items.AY"),
    ("AZ", "إجمالي الإيرادات", None),
    ("BA", "حصة العامل في التأمينات", None),
    ("BB", "حصة العامل في التأمين الصحي", None),
    ("BC", "مبالغ معفاة بقوانين خاصة", None),
    ("BD", "بدلات خاصة معفاة", None),
    ("BE", "علاوة اجتماعية", None),
    ("BF", "الإعفاء الشخصي", None),
    ("BG", "أقساط الفترة السابقة", None),
    ("BH", "نصيب العامل في الأرباح", None),
    ("BI", "صناديق قانون 54/1975", None),
    ("BJ", "صناديق قانون 155/2024", None),
    ("BK", "أقساط تأمين على الحياة", None),
    ("BL", "أقساط تأمين صحي", None),
    ("BM", "أقساط معاشات", None),
    ("BN", "إجمالي مساهمات الصناديق", None),
    ("BO", "إجمالي الخصومات", None),
    ("BP", "صافي دخل الفترة", None),
    ("BQ", "الوعاء السنوي", None),
    ("BR", "ضريبة نوع العمالة", None),
    ("BS", "ضريبة نوع العمالة", None),
    ("BT", "ضريبة نوع العمالة", None),
    ("BU", "إجمالي الضريبة", None),
    ("BV", "ضريبة الفترة", None),
    ("BW", "ضريبة فترات سابقة", None),
    ("BX", "ضريبة فترات سابقة", None),
    ("BY", "ضريبة فترات سابقة", None),
    ("BZ", "ضريبة الفترة حسب المعاملة", None),
    ("CA", "ضريبة الفترة حسب المعاملة", None),
    ("CB", "ضريبة الفترة حسب المعاملة", None),
    ("CC", "صافي المستحق النهائي", None),
    ("CD", "مساهمة صندوق الشهداء", None),
    ("CE", "دعم ذوي الإعاقة", None),
    ("CF", "مبلغ سلفة / قرض", None),
    ("CG", "مكافأة نهاية خدمة غير خاضعة", None),
    ("CH", "رصيد إجازات غير خاضع", None),
    ("CI", "إضافات غير خاضعة أخرى", None),
    ("CJ", "مبالغ محجوزة (نفقة)", None),
    ("CK", "أقساط قروض", None),
    ("CL", "اشتراكات نقابة / نادي", None),
    ("CM", "جزاءات", None),
    ("CN", "أقساط تأمين على الحياة", None),
    ("CO", "خصومات أخرى", None),
    ("CP", "حصة صاحب العمل في التأمينات", None),
    ("CQ", "حصة صاحب العمل في التأمين الصحي", None),
    ("CR", "مساهمة صندوق الشهداء (صاحب العمل)", None),
    ("CS", "الدمغات", None),
    ("CT", "المبلغ المحول فعليًا", None),
]



# ----------------------------------------------------------------------
# Lookup seeding (idempotent, global tables)
# ----------------------------------------------------------------------
# Commodity codes 1..7 and sub-codes 8..51 come from the official ETA VAT
# sales template (vat_sales_template sheet 2). Form-41 transaction natures
# (1..20) and deduction types (1..6) are not named in any template we hold,
# so they stay as explicit placeholders so nobody files an invented label.
_COMMODITY_SEED = [
    ("1", "محلي", "sales"),
    ("2", "صادرات", "sales"),
    ("3", "سلع", "both"),
    ("4", "خدمات", "both"),
    ("5", "آلات ومعدات", "both"),
    ("6", "أجزاء آلات وقطع غيار", "both"),
    ("7", "إعفاءات", "both"),
    ("8", "تبغ خام تمباك", "sales"),
    ("9.01", "بنزين ٨٠ اوكتين ( مستورد )", "sales"),
    ("9.02", "بنزين ٨٠ اوكتين ( محلي )", "sales"),
    ("9.03", "بنزين ٩٠ اوكتين ( مستورد )", "sales"),
    ("9.04", "بنزين ٩٠ اوكتين ( محلي )", "sales"),
    ("9.05", "بنزين ٩٢ اوكتين ( مستورد )", "sales"),
    ("9.06", "بنزين ٩٢ اوكتين ( محلي )", "sales"),
    ("9.07", "بنزين ٩٥ اوكتين ( مستورد )", "sales"),
    ("9.08", "بنزين ٩٥ اوكتين ( محلي )", "sales"),
    ("9.09", "كيروسين", "sales"),
    ("9.1", "سولار", "sales"),
    ("9.11", "ديزل اوبل", "sales"),
    ("9.12", "فويل اويل ( مازوت )", "sales"),
    ("10", "زيوت نباتيه", "sales"),
    ("11", "زيوت حيوانيه", "sales"),
    ("12", "مقرمشات", "sales"),
    ("13", "بطاطس مصنعه", "sales"),
    ("14", "اسمده و مبيدات", "sales"),
    ("14.01", "اسمده", "sales"),
    ("14.02", "مبيدات", "sales"),
    ("15", "جبس", "sales"),
    ("16", "مقاولات", "sales"),
    ("17", "صابون و منظفات", "sales"),
    ("18", "نقل مكيف", "sales"),
    ("19", "الخدمات المهنيه والاستشاريه", "sales"),
    ("20", "انتاج اعلامي", "sales"),
    ("21", "مياه غازيه", "sales"),
    ("22", "جعه غير كحوليه", "sales"),
    ("23.01", "مشروبات مخمره وستيلا", "sales"),
    ("23.011", "مشروبات مخمره وستيلا - نسبه كحول اقل من او يساوي (٨%)", "sales"),
    ("23.012", "مشروبات مخمره وستيلا- نسبه كحول اعلي من (٨%) حتي (١٦%)", "sales"),
    ("23.013", "مشروبات مخمره وستيلا- نسبه كحول اعلي من (١٦%)", "sales"),
    ("23.02", "مشروبات روحيه وكحوليه محلاه", "sales"),
    ("23.021", "مشروبات روحيه وكحوليه - نسبه كحول اقل من او يساوي (٨%)", "sales"),
    ("23.022", "مشروبات روحيه وكحوليه - نسبه كحول اعلي من (٨%) حتي (١٦%)", "sales"),
    ("23.023", "مشروبات روحيه وكحوليه - نسبه كحول اعلي من (١٦%)", "sales"),
    ("24", "البيره الكحوليه", "sales"),
    ("24.01", "البيره الكحوليه - نسبه كحول اقل من او يساوي (٨%)", "sales"),
    ("24.02", "البيره الكحوليه - نسبه كحول اعلي من (٨%) حتي( ١٦%)", "sales"),
    ("24.03", "البيره الكحوليه- نسبه كحول اعلي من ( ١٦%)", "sales"),
    ("25", "مستحضرات و عطور", "sales"),
    ("26.01", "تلفزيونات", "sales"),
    ("26.02", "ثلاجات", "sales"),
    ("26.03", "ديب فريزر", "sales"),
    ("27", "أجهزة تكييف", "sales"),
    ("28", "سيارات الجولف", "sales"),
    ("29", "سيارات ركوب حتى١٦٠٠", "sales"),
    ("30", "سيارات من١٦٠١ حتى ٢٠٠٠", "sales"),
    ("31", "سيارات اعلى من ٢٠٠٠ محلى", "sales"),
    ("32", "سيارات اعلى من٢٠٠٠ مستورد", "sales"),
    ("33", "خدمات اتصالات", "sales"),
    ("34", "كحول ايثيلي", "sales"),
    ("35", "كحول محول", "sales"),
    ("36", "تبغ خام غيره", "sales"),
    ("37", "تبغ مصنوع .. غليون", "sales"),
    ("38", "تبغ مصنوع ..سـجائر توسكاني", "sales"),
    ("39", "تبغ مصنوع ..السـجائر", "sales"),
    ("39.01", "تبغ مصنوع.. السـجائر (شريحة اولي)", "sales"),
    ("39.02", "تبغ مصنوع.. السـجائر (شريحة ثانية)", "sales"),
    ("39.03", "تبغ مصنوع.. السـجائر (شريحة ثالثة)", "sales"),
    ("40", "تبغ مصنوع .. المعسل و النشوق (مستورد)", "sales"),
    ("41", "تبغ مصنوع .. خلاصات وارواح", "sales"),
    ("42", "تبغ مصنوع .. غيرها", "sales"),
    ("43", "تبغ مصنوع .. المعسل و النشوق (محلي)", "sales"),
    ("44", "منتجات التبغ المسخن", "sales"),
    ("45", "السائل الالكترونى", "sales"),
    ("46", "مكون المحل التجارى أو الوحدات الإدارية", "sales"),
    ("47", "أعمال مقاولي الباطن", "sales"),
    ("48", "الكحول الايثيلي خارج الحصه", "sales"),
    ("49", "عينات وهدايا", "sales"),
    ("50", "فروق أسعار", "sales"),
    ("51", "البترول الخام", "sales"),
]


def seed_lookups(db: Session) -> None:
    from app.models.tax import (
        VatCommodityCode, WhtDeductionType, WhtTransactionNature,
    )
    existing_rows = {c.code: c for c in db.query(VatCommodityCode).all()}
    for code, name, applies in _COMMODITY_SEED:
        row = existing_rows.get(code)
        if row is None:
            db.add(VatCommodityCode(code=code, name_ar=name, applies_to=applies))
        else:
            # Keep the official name in sync with the ETA template; never
            # overwrite a name the owner deliberately changed away from the
            # placeholder.
            if row.name_ar.startswith("كود ") and row.name_ar.endswith("— راجع موقع المصلحة"):
                row.name_ar = name
                row.applies_to = applies
    nature_codes = {n.code for n in db.query(WhtTransactionNature.code).all()}
    for n in range(1, 21):
        if n not in nature_codes:
            db.add(WhtTransactionNature(code=n, name_ar=f"كود {n} — راجع موقع المصلحة"))
    type_codes = {t.code for t in db.query(WhtDeductionType.code).all()}
    for n in range(1, 7):
        if n not in type_codes:
            db.add(WhtDeductionType(code=n, name_ar=f"كود {n} — راجع موقع المصلحة"))
    db.flush()
