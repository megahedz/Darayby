"""
Payroll module entities (FEATURE_TAX_RETURNS_PAYROLL.md §4).

Every table is company-scoped. Salaries and national IDs are sensitive: the
API only exposes them to the owner and accountant roles.

Money is Numeric (Decimal), never float, like the rest of the ledger.
"""
from sqlalchemy import (
    Column, Integer, String, Numeric, ForeignKey, Date, Boolean, Text,
    UniqueConstraint,
)
from sqlalchemy.orm import relationship
from .base import Base, SyncableMixin, TimestampMixin, CompanyScopedMixin
from .encrypted_types import EncryptedString, EncryptedDecimal


class Employee(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """تعريف موظف — the fields the payroll return needs (columns B..AA)."""
    __tablename__ = "employees"

    id = Column(Integer, primary_key=True)
    code = Column(String(30), nullable=True)                 # كود الموظف
    full_name = Column(String(200), nullable=False)
    nationality_code = Column(String(2), nullable=True)      # 01..05
    # حقول مشفّرة على مستوى العمود (Phase A) — تُقرأ كأنها نص عادي.
    national_id = Column(EncryptedString("employees", "national_id"), nullable=True)
    passport_no = Column(EncryptedString("employees", "passport_no"), nullable=True)
    new_passport_no = Column(EncryptedString("employees", "new_passport_no"), nullable=True)
    phone = Column(EncryptedString("employees", "phone"), nullable=True)
    work_permit_status = Column(String(2), nullable=True)    # 01..03
    work_permit_no = Column(EncryptedString("employees", "work_permit_no"), nullable=True)
    job_title = Column(String(150), nullable=True)
    branch_name = Column(String(150), nullable=True)
    tax_treatment_code = Column(String(2), nullable=False, default="01")  # 01..08
    original_employer_tax_reg_no = Column(String(20), nullable=True)      # treatment 02
    insurance_status_code = Column(String(2), nullable=True)              # 01..28
    insurance_no = Column(EncryptedString("employees", "insurance_no"), nullable=True)
    # Patch 23: حصة العامل في التأمينات قابلة للتعديل يدويًا لكل موظف. لو
    # المفتاح مفتوح، المبلغ المخزّن هو اللي بيتخصم فعلًا ويدخل وعاء الضريبة
    # كما هو، بدل حساب البرنامج (الحد الأدنى/الأقصى والنسبة).
    insurance_override = Column(Boolean, nullable=False, default=False)
    insurance_override_amount = Column(
        EncryptedDecimal("employees", "insurance_override_amount"), nullable=True)
    insurance_start_date = Column(Date, nullable=True)
    previous_period_instalment = Column(Numeric(18, 2), nullable=False, default=0)
    end_of_service_date = Column(Date, nullable=True)
    insurance_end_date = Column(Date, nullable=True)
    hire_date = Column(Date, nullable=True)
    uhi_status = Column(String(2), nullable=True)            # 01 خاضعة / 02 غير خاضعة
    non_working_wives = Column(Integer, nullable=False, default=0)   # 0..4
    dependents = Column(Integer, nullable=False, default=0)
    # Phase C: رقم الحساب البنكي للموظف مشفّر.
    bank_account = Column(EncryptedString("employees", "bank_account"), nullable=True)
    is_active = Column(Boolean, default=True, nullable=False)
    notes = Column(Text, nullable=True)

    components = relationship(
        "EmployeeSalaryComponent", back_populates="employee",
        cascade="all, delete-orphan",
    )


class EmployeeSalaryComponent(Base, TimestampMixin):
    """One line of the default monthly salary structure (earning or deduction)."""
    __tablename__ = "employee_salary_components"

    id = Column(Integer, primary_key=True)
    employee_id = Column(Integer, ForeignKey("employees.id"), nullable=False, index=True)
    name_ar = Column(String(150), nullable=False)
    kind = Column(String(10), nullable=False, default="earning")  # earning / deduction
    column_code = Column(String(3), nullable=True)   # payroll-return column, e.g. AB
    amount = Column(EncryptedDecimal("employee_salary_components", "amount"),
                    nullable=False, default=0)
    taxable = Column(Boolean, default=True, nullable=False)
    insurable = Column(Boolean, default=True, nullable=False)
    position = Column(Integer, nullable=False, default=0)
    # Patch 23: البند إما مبلغ ثابت أو ساعات (إضافي/عطلة رسمية) تُحسب من
    # أجر الساعة والعلاوة القانونية — payroll_components.py.
    calc_kind = Column(String(12), nullable=False, default="fixed")
    hours = Column(Numeric(6, 2), nullable=False, default=0)

    employee = relationship("Employee", back_populates="components")


class PayrollSettings(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """معدلات السنة — editable configuration, never hard-coded rates."""
    __tablename__ = "payroll_settings"

    id = Column(Integer, primary_key=True)
    year = Column(Integer, nullable=False)
    insurable_min = Column(Numeric(18, 2), nullable=False, default=2700)
    insurable_max = Column(Numeric(18, 2), nullable=False, default=16700)
    employee_si_rate = Column(Numeric(6, 3), nullable=False, default=11)
    employer_si_rate = Column(Numeric(6, 3), nullable=False, default=18.75)
    uhi_employee_rate = Column(Numeric(6, 3), nullable=False, default=0)
    uhi_employer_rate = Column(Numeric(6, 3), nullable=False, default=0)
    personal_exemption = Column(Numeric(18, 2), nullable=False, default=20000)
    flat_tax_rate = Column(Numeric(6, 3), nullable=False, default=10)
    stamp_duty = Column(Numeric(18, 2), nullable=False, default=0)
    martyrs_rate = Column(Numeric(6, 3), nullable=False, default=0)
    disability_rate = Column(Numeric(6, 3), nullable=False, default=0)
    max_days = Column(Integer, nullable=False, default=30)
    # Patch 23: علاوات ساعات العمل الإضافي ويوم العطلة الرسمية (قانون العمل
    # 14/2025 م.121 و129) وأساس أجر الساعة.
    overtime_day_premium = Column(Numeric(6, 3), nullable=False, default=35)
    overtime_night_premium = Column(Numeric(6, 3), nullable=False, default=70)
    holiday_premium = Column(Numeric(6, 3), nullable=False, default=200)
    work_days_per_month = Column(Integer, nullable=False, default=30)
    work_hours_per_day = Column(Integer, nullable=False, default=8)
    confirmed_by = Column(Integer, ForeignKey("users.id"), nullable=True)
    confirmed_at = Column(Date, nullable=True)

    brackets = relationship(
        "PayrollTaxBracket", back_populates="settings", cascade="all, delete-orphan",
    )

    __table_args__ = (
        UniqueConstraint("company_id", "year", name="uq_payroll_settings_year"),
    )


class PayrollTaxBracket(Base, TimestampMixin):
    """شريحة ضريبية — `up_to` NULL means the top bracket (no ceiling)."""
    __tablename__ = "payroll_tax_brackets"

    id = Column(Integer, primary_key=True)
    settings_id = Column(Integer, ForeignKey("payroll_settings.id"), nullable=False, index=True)
    up_to = Column(Numeric(18, 2), nullable=True)
    rate = Column(Numeric(6, 3), nullable=False, default=0)
    position = Column(Integer, nullable=False, default=0)

    settings = relationship("PayrollSettings", back_populates="brackets")


class PayrollRun(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """كشف مرتبات شهر — draft → approved (read-only) → paid."""
    __tablename__ = "payroll_runs"

    id = Column(Integer, primary_key=True)
    period = Column(String(7), nullable=False, index=True)   # YYYY-MM
    status = Column(String(20), nullable=False, default="draft")  # draft / approved / paid
    gross_total = Column(Numeric(18, 2), nullable=False, default=0)
    net_total = Column(Numeric(18, 2), nullable=False, default=0)
    tax_total = Column(Numeric(18, 2), nullable=False, default=0)
    employee_si_total = Column(Numeric(18, 2), nullable=False, default=0)
    employer_si_total = Column(Numeric(18, 2), nullable=False, default=0)
    journal_entry_id = Column(Integer, ForeignKey("journal_entries.id"), nullable=True)
    payment_journal_entry_id = Column(Integer, ForeignKey("journal_entries.id"), nullable=True)
    approved_by = Column(Integer, ForeignKey("users.id"), nullable=True)
    approved_at = Column(Date, nullable=True)
    paid_at = Column(Date, nullable=True)

    lines = relationship("PayrollLine", back_populates="run", cascade="all, delete-orphan")

    __table_args__ = (
        UniqueConstraint("company_id", "period", name="uq_payroll_run_period"),
    )


class PayrollLine(Base, TimestampMixin):
    """سطر موظف داخل الكشف — كل خطوة حساب محفوظة (breakdown)."""
    __tablename__ = "payroll_lines"

    id = Column(Integer, primary_key=True)
    run_id = Column(Integer, ForeignKey("payroll_runs.id"), nullable=False, index=True)
    employee_id = Column(Integer, ForeignKey("employees.id"), nullable=False, index=True)
    # Phase B: مبالغ سطر المرتب مشفّرة (إجماليات payroll_runs نفسها غير مشفّرة
    # بوعي — نفس الأرقام موجودة في القيود المحاسبية غير المشفّرة).
    days_worked = Column(Integer, nullable=False, default=30)
    gross = Column(EncryptedDecimal("payroll_lines", "gross"),
                   nullable=False, default=0)
    insurable_wage = Column(EncryptedDecimal("payroll_lines", "insurable_wage"),
                            nullable=False, default=0)
    employee_si = Column(EncryptedDecimal("payroll_lines", "employee_si"),
                         nullable=False, default=0)
    employer_si = Column(EncryptedDecimal("payroll_lines", "employer_si"),
                         nullable=False, default=0)
    uhi_employee = Column(EncryptedDecimal("payroll_lines", "uhi_employee"),
                          nullable=False, default=0)
    uhi_employer = Column(EncryptedDecimal("payroll_lines", "uhi_employer"),
                          nullable=False, default=0)
    taxable = Column(EncryptedDecimal("payroll_lines", "taxable"),
                     nullable=False, default=0)
    tax = Column(EncryptedDecimal("payroll_lines", "tax"),
                 nullable=False, default=0)
    martyrs_fund = Column(EncryptedDecimal("payroll_lines", "martyrs_fund"),
                          nullable=False, default=0)
    other_deductions = Column(
        EncryptedDecimal("payroll_lines", "other_deductions"),
        nullable=False, default=0)
    additions = Column(EncryptedDecimal("payroll_lines", "additions"),
                       nullable=False, default=0)
    net_pay = Column(EncryptedDecimal("payroll_lines", "net_pay"),
                     nullable=False, default=0)
    ytd_tax_before = Column(
        EncryptedDecimal("payroll_lines", "ytd_tax_before"),
        nullable=False, default=0)
    # JSON بكل خطوة (نفس الأرقام الحساسة) — Phase B كمان.
    breakdown = Column(EncryptedString("payroll_lines", "breakdown"), nullable=True)

    run = relationship("PayrollRun", back_populates="lines")
    items = relationship(
        "PayrollLineItem", back_populates="line", cascade="all, delete-orphan",
    )


class PayrollLineItem(Base, TimestampMixin):
    """One earnings/deductions item of a payroll line (feeds the return columns)."""
    __tablename__ = "payroll_line_items"

    id = Column(Integer, primary_key=True)
    line_id = Column(Integer, ForeignKey("payroll_lines.id"), nullable=False, index=True)
    name_ar = Column(String(150), nullable=False)
    kind = Column(String(10), nullable=False, default="earning")
    column_code = Column(String(3), nullable=True)   # AB..CT
    amount = Column(EncryptedDecimal("payroll_line_items", "amount"),
                    nullable=False, default=0)
    taxable = Column(Boolean, default=True, nullable=False)
    insurable = Column(Boolean, default=True, nullable=False)
    non_taxable = Column(Boolean, default=False, nullable=False)  # محملة على صاحب العمل
    # Patch 23: نفس نوع حساب البند وساعاته كما في هيكل الأجر، عشان يظهر في
    # كشف المرتبات والإقرار.
    calc_kind = Column(String(12), nullable=False, default="fixed")
    hours = Column(Numeric(6, 2), nullable=False, default=0)

    line = relationship("PayrollLine", back_populates="items")
