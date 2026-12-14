"""
Payroll engine (FEATURE_TAX_RETURNS_PAYROLL.md §4).

Everything here is Decimal and every intermediate step is stored on the line
(and in `breakdown`) so the approver can see how a net pay was reached.

Calculation order for one employee-month:
    gross          = sum of earnings items
    insurable      = insurable earnings clamped to [min, max] of the year
    employee_si    = employee rate × insurable
    employer_si    = employer rate × insurable
    uhi_*          = UHI rates × insurable (status 01 only)
    taxable        = taxable earnings − employee_si − UHI employee
    tax            = annual liability on the annualised year-to-date taxable
                     amount × months elapsed ÷ 12, minus tax already withheld
                     earlier in the same tax year (cumulative reconciliation)
    net            = gross − employee_si − UHI employee − tax
                     − martyrs − other deductions

The module never hard-codes a rate: it reads `PayrollSettings` (per company,
per year) whose defaults are only a starting point the owner must confirm.
"""
from __future__ import annotations

from datetime import date
from decimal import Decimal
from typing import Optional

from sqlalchemy.orm import Session

from app.models.payroll import (
    Employee, PayrollLine, PayrollLineItem, PayrollRun, PayrollSettings,
    PayrollTaxBracket,
)
from app.accounting.erp_posting import ErpLedger, ErpLine, money, ErpPostingError


class PayrollError(ValueError):
    """Caller-fixable payroll problem (no lines, bad status, unconfirmed rates)."""


DEFAULT_BRACKETS: list[tuple[Optional[Decimal], Decimal]] = [
    (Decimal("40000"), Decimal("0")),
    (Decimal("55000"), Decimal("10")),
    (Decimal("70000"), Decimal("15")),
    (Decimal("200000"), Decimal("20")),
    (Decimal("400000"), Decimal("22.5")),
    (Decimal("1200000"), Decimal("25")),
    (None, Decimal("27.5")),
]


def period_of(d: date) -> str:
    return f"{d.year:04d}-{d.month:02d}"


def _dec(value) -> Decimal:
    """SQLAlchemy may hand back the Python default (float) before a refresh,
    so every configured amount/rate is normalised to Decimal here."""
    return Decimal(str(value if value is not None else 0))


def hourly_wage(items: list[dict], settings: PayrollSettings) -> Decimal:
    """أجر الساعة الأصلية (قانون العمل 14/2025 م.121).

    الأجر الشهري الثابت ÷ (أيام الشهر × ساعات اليوم) — 30 × 8 = 240 افتراضيًا.
    بنود الساعات مستبعدة من الأساس عشان مايتضاعفش حسابها.
    """
    days = int(settings.work_days_per_month or 30) or 30
    hours = int(settings.work_hours_per_day or 8) or 8
    monthly = money(sum((money(i.get("amount", 0)) for i in items
                         if i.get("kind", "earning") == "earning"
                         and (i.get("calc_kind") or "fixed") == "fixed"),
                        Decimal("0.00")))
    if monthly <= 0:
        return Decimal("0.00")
    return monthly / Decimal(days * hours)


def hour_component_amount(kind: str, hours, hourly, settings: PayrollSettings) -> Decimal:
    """مبلغ بند الساعات = ساعات × أجر الساعة × (1 + العلاوة).

    إضافي نهارًا: +35% (م.121). يوم عطلة رسمية: +200% إضافةً لأجر اليوم
    (م.129) — أي 3 أمثال أجر الساعة.
    """
    premium = _dec(settings.overtime_day_premium if kind == "overtime"
                   else settings.holiday_premium)
    return money(_dec(hours) * _dec(hourly) * (Decimal("1") + premium / Decimal("100")))


def refresh_hour_items(line: PayrollLine, settings: PayrollSettings) -> None:
    """يحسب مبلغ بنود الساعات ويحفظه على بند السطر؛ البنود الثابتة لا تُمس."""
    hourly = hourly_wage(line_items(None, line), settings)
    for row in line.items:
        kind = row.calc_kind or "fixed"
        if kind in ("overtime", "holiday"):
            row.amount = hour_component_amount(kind, row.hours or 0, hourly, settings)


def resolved_items(items: list[dict], settings: PayrollSettings) -> list[dict]:
    """نفس البنود بمبالغ محسوبة: بنود الساعات تُحسب من الساعات وأجر الساعة،
    والباقي بمبلغه المخزّن."""
    hourly = hourly_wage(items, settings)
    out: list[dict] = []
    for item in items:
        row = dict(item)
        kind = row.get("calc_kind") or "fixed"
        if kind in ("overtime", "holiday"):
            row["amount"] = hour_component_amount(
                kind, row.get("hours") or 0, hourly, settings)
        out.append(row)
    return out


def parse_period(period: str) -> tuple[int, int]:
    try:
        year, month = period.split("-")
        y, m = int(year), int(month)
    except (ValueError, AttributeError):
        raise PayrollError("الشهر لازم يكون بالشكل YYYY-MM (مثال 2026-12).")
    if not (1 <= m <= 12) or not (2000 <= y <= 2100):
        raise PayrollError("شهر غير صحيح.")
    return y, m


# ----------------------------------------------------------------------
# Settings
# ----------------------------------------------------------------------
def get_settings(db: Session, company_id: int, year: int) -> PayrollSettings:
    """Return the year's settings, creating them with the documented defaults
    on first use (they stay unconfirmed until the owner confirms them)."""
    settings = (
        db.query(PayrollSettings)
        .filter(PayrollSettings.company_id == company_id, PayrollSettings.year == year)
        .one_or_none()
    )
    if settings is None:
        settings = PayrollSettings(company_id=company_id, year=year)
        db.add(settings)
        db.flush()
        for i, (up_to, rate) in enumerate(DEFAULT_BRACKETS):
            db.add(PayrollTaxBracket(settings_id=settings.id, up_to=up_to,
                                     rate=rate, position=i))
        db.flush()
    return settings


def brackets_of(settings: PayrollSettings) -> list[tuple[Optional[Decimal], Decimal]]:
    rows = sorted(settings.brackets, key=lambda b: (b.position, b.id or 0))
    if not rows:
        return DEFAULT_BRACKETS
    return [(b.up_to, b.rate) for b in rows]


# ----------------------------------------------------------------------
# إلغاء الشرائح الأدنى فوق 600,000 (المادة 8 كما استُبدلت بالقانون 7/2024)
# ----------------------------------------------------------------------
PHASE_OUT_THRESHOLDS: tuple[Decimal, ...] = (
    Decimal("600000"), Decimal("700000"), Decimal("800000"),
    Decimal("900000"), Decimal("1200000"),
)


def dropped_brackets(taxable_annual: Decimal,
                     brackets: list[tuple[Optional[Decimal], Decimal]]) -> int:
    """عدد الشرائح الأدنى اللي بتسقط لصافي الدخل السنوي ده.

    جدول المادة (8): لحد 600,000 جنيه مفيش إلغاء. بعد كده كل زيادة بتلغي
    شريحة من تحت: 600,001–700,000 تلغي شريحة 0% (فيبدأ الحساب من 10%)،
    700,001–800,000 تلغي 10% كمان، 800,001–900,000 تلغي 15%،
    900,001–1,200,000 تلغي 20%، وفوق 1,200,000 تلغي 22.5% فتبدأ من 25%.
    """
    if taxable_annual <= PHASE_OUT_THRESHOLDS[0]:
        return 0
    steps = sum(1 for limit in PHASE_OUT_THRESHOLDS if taxable_annual > limit)
    return min(steps, max(0, len(brackets) - 1))


def effective_brackets(taxable_annual: Decimal,
                       brackets: list[tuple[Optional[Decimal], Decimal]]
                       ) -> list[tuple[Optional[Decimal], Decimal]]:
    """الشرائح الفعلية: الشريحة الأولى بتبدأ من صفر بنسبة أول شريحة ما اتلغتش."""
    steps = dropped_brackets(taxable_annual, brackets)
    if steps == 0:
        return brackets
    first_up_to, first_rate = brackets[steps]
    return [(first_up_to, first_rate)] + list(brackets[steps + 1:])


def annual_tax(taxable_annual: Decimal,
               brackets: list[tuple[Optional[Decimal], Decimal]]) -> Decimal:
    """Progressive tax on one year's taxable income — Art. 8 of Law 91/2005 as
    replaced by Law 7/2024, including the phase-out of the lowest brackets for
    net income above 600,000."""
    taxable_annual = money(taxable_annual)
    if taxable_annual <= 0:
        return money(0)
    brackets = effective_brackets(taxable_annual, brackets)
    tax = Decimal("0")
    lower = Decimal("0")
    for up_to, rate in brackets:
        upper = taxable_annual if up_to is None else min(taxable_annual, Decimal(up_to))
        if upper > lower:
            tax += (upper - lower) * Decimal(rate) / Decimal("100")
        lower = upper if up_to is None else Decimal(up_to)
        if up_to is None or taxable_annual <= lower:
            break
    return money(tax)


# ----------------------------------------------------------------------
# One employee-month
# ----------------------------------------------------------------------
def calc_line(
    settings: PayrollSettings,
    *,
    employee: Employee,
    items: list[dict],
    days_worked: int = 30,
    ytd_tax_before: Decimal = Decimal("0"),
    ytd_taxable_before: Decimal = Decimal("0"),
    months_elapsed: int = 1,
) -> dict:
    """Pure calculation: items → every figure of the payroll line.

    `items` are dicts with name_ar, kind ('earning'/'deduction'), amount,
    taxable, insurable, column_code. Nothing is written to the database.
    """
    max_days = settings.max_days or 30
    days = max(0, min(int(days_worked or 0), max_days))
    day_factor = Decimal(days) / Decimal(max_days)

    dec = _dec
    items = resolved_items(items, settings)

    earnings = [i for i in items if i.get("kind", "earning") == "earning"]
    deductions = [i for i in items if i.get("kind") == "deduction"]

    def total(rows: list[dict], flag: Optional[str] = None) -> Decimal:
        """مجموع البنود: الثابتة بتتوزّع بنسبة أيام العمل، وبنود الساعات
        بتتدفع كاملة لأنها عن ساعات عملت فعلًا (مش أيام شهر)."""
        fixed = Decimal("0.00")
        extra = Decimal("0.00")
        for item in rows:
            if flag is not None and not item.get(flag, True):
                continue
            amount = money(item.get("amount", 0))
            if (item.get("calc_kind") or "fixed") == "fixed":
                fixed += amount
            else:
                extra += amount
        return money(fixed * day_factor + extra)

    gross = total(earnings)
    insurable_raw = total(earnings, "insurable")
    taxable_earnings = total(earnings, "taxable")

    manual_si: Optional[Decimal] = None
    if getattr(employee, "insurance_override", False):
        raw_override = getattr(employee, "insurance_override_amount", None)
        if raw_override is not None:
            manual_si = money(dec(raw_override))
            if manual_si < 0:
                manual_si = Decimal("0.00")

    if manual_si is not None:
        # الحصة اليدوية هي اللي بتتخصم فعلًا وبتدخل وعاء الضريبة كما هي، والأجر
        # التأميني المشتق منها هو أساس حصة صاحب العمل والتأمين الصحي — عشان
        # السطر يفضل متسق (أساس × نسبة = المبلغ).
        employee_si = manual_si
        rate = dec(settings.employee_si_rate)
        insurable = (money(employee_si * Decimal("100") / rate)
                     if rate > 0 else Decimal("0.00"))
        employer_si = money(insurable * dec(settings.employer_si_rate) / Decimal("100"))
        si_source = "manual"
    else:
        insurable = insurable_raw
        # A line with no insurable earnings (no salary structure yet) must not be
        # charged the minimum contribution out of thin air.
        if insurable_raw > 0:
            if insurable < dec(settings.insurable_min):
                insurable = money(dec(settings.insurable_min))
            if insurable > dec(settings.insurable_max):
                insurable = money(dec(settings.insurable_max))
        else:
            insurable = Decimal("0.00")

        employee_si = money(insurable * dec(settings.employee_si_rate) / Decimal("100"))
        employer_si = money(insurable * dec(settings.employer_si_rate) / Decimal("100"))
        if employee_si > gross:
            employee_si = gross
        si_source = "computed"

    uhi_employee = Decimal("0.00")
    uhi_employer = Decimal("0.00")
    if (employee.uhi_status or "01") == "01" and insurable:
        uhi_employee = money(insurable * dec(settings.uhi_employee_rate) / Decimal("100"))
        uhi_employer = money(insurable * dec(settings.uhi_employer_rate) / Decimal("100"))

    taxable = taxable_earnings - employee_si - uhi_employee
    if taxable < 0:
        taxable = Decimal("0.00")
    taxable = money(taxable)

    if (employee.tax_treatment_code or "01") == "02":
        # ضريبة قطعية 10% على الأجر الشامل (معاملة 02).
        tax = money(taxable * dec(settings.flat_tax_rate) / Decimal("100"))
        method = "flat"
    else:
        # التسوية التراكمية: بنحسب الضريبة المستحقة عن السنة حتى الشهر ده على
        # أساس الوعاء السنوي للفترة (الوعاء المتراكم ÷ عدد الشهور × 12)، وبنخصم
        # منها اللي اتخصم فعلًا في الشهور السابقة. الخصم القديم كان بيطرح إجمالي
        # اللي اتخصم من حصة شهر واحد بس، فالشهر التاني كان بيطلع صفر ويفضل صفر
        # لآخر السنة (راجع todo 13/12).
        months = max(1, int(months_elapsed or 1))
        ytd_base = money(ytd_taxable_before) + taxable
        annualised_ytd = money(ytd_base * Decimal("12") / Decimal(months))
        liability_to_date = annual_tax(
            annualised_ytd - money(dec(settings.personal_exemption)),
            brackets_of(settings))
        due_to_date = money(liability_to_date * Decimal(months) / Decimal("12"))
        tax = due_to_date - money(ytd_tax_before)
        if tax < 0:
            tax = Decimal("0.00")
        tax = money(tax)
        method = "cumulative"

    martyrs = money(
        sum((money(i.get("amount", 0)) for i in deductions
             if (i.get("column_code") or "") in ("CD", "CR")), Decimal("0.00")) * day_factor
    )
    other_deductions = money(
        sum((money(i.get("amount", 0)) for i in deductions
             if (i.get("column_code") or "") not in ("CD", "CR")), Decimal("0.00")) * day_factor
    )

    net = gross - employee_si - uhi_employee - tax - martyrs - other_deductions
    net = money(net)

    return {
        "days_worked": days,
        "gross": gross,
        "insurable_wage": insurable,
        "employee_si": employee_si,
        "employer_si": employer_si,
        "uhi_employee": uhi_employee,
        "uhi_employer": uhi_employer,
        "taxable": taxable,
        "tax": tax,
        "martyrs_fund": martyrs,
        "other_deductions": other_deductions,
        "net_pay": net,
        "method": method,
        "si_source": si_source,
        "ytd_taxable_before": money(ytd_taxable_before),
        "months_elapsed": max(1, int(months_elapsed or 1)),
        "annual_tax": annual_tax(money(taxable * Decimal("12")) - money(dec(settings.personal_exemption)),
                                 brackets_of(settings)) if method != "flat" else money(0),
    }


def employee_items(db: Session, employee: Employee) -> list[dict]:
    return [
        {
            "name_ar": c.name_ar,
            "kind": c.kind,
            "amount": c.amount,
            "taxable": c.taxable,
            "insurable": c.insurable,
            "column_code": c.column_code,
            "calc_kind": getattr(c, "calc_kind", None) or "fixed",
            "hours": getattr(c, "hours", 0) or 0,
        }
        for c in sorted(employee.components, key=lambda c: (c.position, c.id or 0))
    ]


def line_items(db: Optional[Session], line: PayrollLine) -> list[dict]:
    return [
        {
            "name_ar": i.name_ar,
            "kind": i.kind,
            "amount": i.amount,
            "taxable": i.taxable,
            "insurable": i.insurable,
            "column_code": i.column_code,
            "calc_kind": getattr(i, "calc_kind", None) or "fixed",
            "hours": getattr(i, "hours", 0) or 0,
        }
        for i in sorted(line.items, key=lambda i: (i.id or 0))
    ]


def ytd_tax(db: Session, company_id: int, employee_id: int, year: int,
            before_period: str) -> Decimal:
    """Tax already withheld for this employee earlier in the same tax year."""
    rows = (
        db.query(PayrollLine.tax)
        .join(PayrollRun, PayrollRun.id == PayrollLine.run_id)
        .filter(
            PayrollRun.company_id == company_id,
            PayrollRun.period.like(f"{year:04d}-%"),
            PayrollRun.period < before_period,
            PayrollRun.status.in_(("approved", "paid")),
            PayrollLine.employee_id == employee_id,
        )
        .all()
    )
    return money(sum((r[0] or Decimal("0") for r in rows), Decimal("0.00")))


def ytd_taxable(db: Session, company_id: int, employee_id: int, year: int,
                before_period: str) -> Decimal:
    """الوعاء الخاضع للضريبة في الشهور السابقة من نفس السنة (نفس شروط ytd_tax)."""
    rows = (
        db.query(PayrollLine.taxable)
        .join(PayrollRun, PayrollRun.id == PayrollLine.run_id)
        .filter(
            PayrollRun.company_id == company_id,
            PayrollRun.period.like(f"{year:04d}-%"),
            PayrollRun.period < before_period,
            PayrollRun.status.in_(("approved", "paid")),
            PayrollLine.employee_id == employee_id,
        )
        .all()
    )
    return money(sum((r[0] or Decimal("0") for r in rows), Decimal("0.00")))


def months_elapsed(db: Session, company_id: int, employee_id: int, year: int,
                   period: str) -> int:
    """عدد شهور السنة اللي لها سطر مرتبات معتمد لهذا الموظف حتى الشهر ده،
    شامل الشهر الحالي — أساس تحويل الوعاء المتراكم لوعاء سنوي."""
    rows = (
        db.query(PayrollRun.period)
        .join(PayrollLine, PayrollLine.run_id == PayrollRun.id)
        .filter(
            PayrollRun.company_id == company_id,
            PayrollRun.period.like(f"{year:04d}-%"),
            PayrollRun.period <= period,
            PayrollRun.status.in_(("approved", "paid")),
            PayrollLine.employee_id == employee_id,
        )
        .all()
    )
    return max(1, len({r[0] for r in rows}) + 1)


# ----------------------------------------------------------------------
# Runs
# ----------------------------------------------------------------------
def apply_calc(db: Session, line: PayrollLine, calc: dict) -> None:
    line.days_worked = calc["days_worked"]
    line.gross = calc["gross"]
    line.insurable_wage = calc["insurable_wage"]
    line.employee_si = calc["employee_si"]
    line.employer_si = calc["employer_si"]
    line.uhi_employee = calc["uhi_employee"]
    line.uhi_employer = calc["uhi_employer"]
    line.taxable = calc["taxable"]
    line.tax = calc["tax"]
    line.martyrs_fund = calc["martyrs_fund"]
    line.other_deductions = calc["other_deductions"]
    line.net_pay = calc["net_pay"]
    import json
    line.breakdown = json.dumps(
        {k: (str(v) if isinstance(v, Decimal) else v) for k, v in calc.items()},
        ensure_ascii=False,
    )


def run_totals(db: Session, run: PayrollRun) -> None:
    lines = run.lines
    run.gross_total = money(sum((l.gross for l in lines), Decimal("0.00")))
    run.net_total = money(sum((l.net_pay for l in lines), Decimal("0.00")))
    run.tax_total = money(sum((l.tax for l in lines), Decimal("0.00")))
    run.employee_si_total = money(sum((l.employee_si for l in lines), Decimal("0.00")))
    run.employer_si_total = money(sum((l.employer_si for l in lines), Decimal("0.00")))


def create_run(db: Session, company_id: int, period: str) -> PayrollRun:
    """Draft a run for the month with one line per active employee."""
    year, _ = parse_period(period)
    existing = (
        db.query(PayrollRun)
        .filter(PayrollRun.company_id == company_id, PayrollRun.period == period)
        .one_or_none()
    )
    if existing is not None:
        return existing
    settings = get_settings(db, company_id, year)
    employees = (
        db.query(Employee)
        .filter(Employee.company_id == company_id, Employee.is_active.is_(True))
        .order_by(Employee.id)
        .all()
    )
    if not employees:
        raise PayrollError("لا يوجد موظفون نشطون. أضف موظفًا أولًا.")
    run = PayrollRun(company_id=company_id, period=period, status="draft")
    db.add(run)
    db.flush()
    for emp in employees:
        ytd_tax_amount = ytd_tax(db, company_id, emp.id, year, period)
        ytd_base = ytd_taxable(db, company_id, emp.id, year, period)
        months = months_elapsed(db, company_id, emp.id, year, period)
        line = PayrollLine(run_id=run.id, employee_id=emp.id, days_worked=settings.max_days or 30,
                           ytd_tax_before=ytd_tax_amount)
        db.add(line)
        db.flush()
        for item in employee_items(db, emp):
            db.add(PayrollLineItem(
                line_id=line.id, name_ar=item["name_ar"], kind=item["kind"],
                column_code=item["column_code"], amount=item["amount"],
                taxable=item["taxable"], insurable=item["insurable"],
                calc_kind=item["calc_kind"], hours=item["hours"],
            ))
        db.flush()
        db.refresh(line)
        refresh_hour_items(line, settings)
        apply_calc(db, line, calc_line(
            settings, employee=emp, items=line_items(db, line),
            days_worked=line.days_worked, ytd_tax_before=ytd_tax_amount,
            ytd_taxable_before=ytd_base, months_elapsed=months,
        ))
    db.flush()
    run_totals(db, run)
    db.flush()
    return run


def recalc_line(db: Session, line: PayrollLine) -> None:
    run = line.run
    if run.status != "draft":
        raise PayrollError("الكشف معتمد — التعديل يتم بكشف تسوية جديد.")
    year, _ = parse_period(run.period)
    settings = get_settings(db, run.company_id, year)
    employee = db.get(Employee, line.employee_id)
    if employee is None:
        raise PayrollError("الموظف غير موجود.")
    refresh_hour_items(line, settings)
    # اللي اتخصم قبل كده بيتقرأ من الداتا وقت كل حساب (مش من قيمة مخزّنة
    # وقت إنشاء الكشف) عشان اعتماد شهر قديم بعد الإنشاء ما يسبش الأساس قديم.
    line.ytd_tax_before = ytd_tax(db, run.company_id, employee.id, year, run.period)
    apply_calc(db, line, calc_line(
        settings, employee=employee, items=line_items(db, line),
        days_worked=line.days_worked, ytd_tax_before=line.ytd_tax_before,
        ytd_taxable_before=ytd_taxable(db, run.company_id, employee.id, year, run.period),
        months_elapsed=months_elapsed(db, run.company_id, employee.id, year, run.period),
    ))
    db.flush()
    run_totals(db, run)
    db.flush()


def approve_run(db: Session, run: PayrollRun, user_id: Optional[int]) -> PayrollRun:
    """Approve the draft and post ONE balanced journal entry."""
    if run.status != "draft":
        raise PayrollError("الكشف معتمد بالفعل.")
    if not run.lines:
        raise PayrollError("الكشف فاضي.")
    year, month = parse_period(run.period)
    entry_date = date(year, month, 1)

    def total(attr: str) -> Decimal:
        return money(sum((getattr(l, attr) for l in run.lines), Decimal("0.00")))

    gross = total("gross")
    employee_si = total("employee_si")
    employer_si = total("employer_si")
    uhi_employee = total("uhi_employee")
    uhi_employer = total("uhi_employer")
    tax = total("tax")
    martyrs = total("martyrs_fund")
    other = total("other_deductions")
    net = total("net_pay")

    lines: list[ErpLine] = []
    if gross:
        lines.append(ErpLine(debit=gross, role="SALARIES_EXPENSE"))
    if employer_si:
        lines.append(ErpLine(debit=employer_si, role="SI_EXPENSE"))
    if uhi_employer:
        lines.append(ErpLine(debit=uhi_employer, role="UHI_EXPENSE"))
    if net:
        lines.append(ErpLine(credit=net, role="SALARIES_PAYABLE"))
    if employee_si:
        lines.append(ErpLine(credit=employee_si, role="SI_EMPLOYEE"))
    if employer_si:
        lines.append(ErpLine(credit=employer_si, role="SI_EMPLOYER"))
    uhi_payable = uhi_employee + uhi_employer
    if uhi_payable:
        lines.append(ErpLine(credit=uhi_payable, role="UHI_PAYABLE"))
    if tax:
        lines.append(ErpLine(credit=tax, role="PAYROLL_TAX_PAYABLE"))
    if martyrs:
        lines.append(ErpLine(credit=martyrs, role="MARTYRS_FUND_PAYABLE"))
    if other:
        lines.append(ErpLine(credit=other, role="EMPLOYEE_DEDUCTIONS_PAYABLE"))

    entry = ErpLedger.post(
        db, company_id=run.company_id, entry_date=entry_date,
        reference_type="payroll_run", reference_id=run.id,
        description=f"كشف مرتبات {run.period}", lines=lines,
    )
    run.status = "approved"
    run.journal_entry_id = entry.id
    run.approved_by = user_id
    run.approved_at = date.today()
    run_totals(db, run)
    db.flush()
    return run


def pay_run(db: Session, run: PayrollRun, *, entry_date: Optional[date] = None,
            method: str = "bank") -> PayrollRun:
    """صرف المرتبات: Dr المرتبات المستحقة / Cr خزينة أو بنك."""
    if run.status != "approved":
        raise PayrollError("لازم اعتماد الكشف قبل الصرف.")
    if not run.net_total:
        raise PayrollError("لا يوجد صافي مستحق للصرف.")
    entry = ErpLedger.post(
        db, company_id=run.company_id, entry_date=entry_date or date.today(),
        reference_type="payroll_payment", reference_id=run.id,
        description=f"صرف مرتبات {run.period}",
        lines=[
            ErpLine(debit=money(run.net_total), role="SALARIES_PAYABLE"),
            ErpLine(credit=money(run.net_total), role="BANK" if method == "bank" else "CASH"),
        ],
    )
    run.status = "paid"
    run.payment_journal_entry_id = entry.id
    run.paid_at = entry_date or date.today()
    db.flush()
    return run
