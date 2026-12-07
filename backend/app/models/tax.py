"""
Tax-return entities (see FEATURE_TAX_RETURNS_PAYROLL.md).

Three groups live here:

  * lookup tables (global, not company-scoped): the ETA code lists we are
    allowed to seed — VAT commodity types, schedule goods, Form-41
    transaction natures and deduction types. Codes whose real Arabic names
    were not supplied are seeded as «كود N — راجع موقع المصلحة» so nobody
    accidentally files an invented label;
  * `WhtDeduction` — one row per withheld amount, the source of Form 41;
  * `TaxReturnExport` / `TaxPeriodLock` — what was exported, by whom, and
    which return periods are locked after submission.
"""
from sqlalchemy import (
    Column, Integer, String, Numeric, ForeignKey, Date, Boolean, Text,
    LargeBinary, UniqueConstraint,
)
from .base import Base, SyncableMixin, TimestampMixin, CompanyScopedMixin
from .encrypted_types import EncryptedString


# ======================================================================
# Global lookup tables (ETA code lists)
# ======================================================================
class VatCommodityCode(Base, TimestampMixin):
    """نوع السلعة — the code list behind column COMM_TYPE_S / COMM_TYPE_P."""
    __tablename__ = "vat_commodity_codes"

    id = Column(Integer, primary_key=True)
    code = Column(String(10), nullable=False, index=True)
    name_ar = Column(String(200), nullable=False)
    applies_to = Column(String(20), nullable=False, default="both")  # sales / purchases / both
    is_active = Column(Boolean, default=True, nullable=False)


class VatScheduleGood(Base, TimestampMixin):
    """أصناف الجدول — old/new code pairs; new documents always use `new_code`."""
    __tablename__ = "vat_schedule_goods"

    id = Column(Integer, primary_key=True)
    name_ar = Column(String(250), nullable=False)
    old_code = Column(String(20), nullable=True)
    new_code = Column(String(20), nullable=True, index=True)


class WhtTransactionNature(Base, TimestampMixin):
    """طبيعة المعاملة في نموذج 41 — codes 1..20."""
    __tablename__ = "wht_transaction_natures"

    id = Column(Integer, primary_key=True)
    code = Column(Integer, nullable=False, unique=True)
    name_ar = Column(String(200), nullable=False)


class WhtDeductionType(Base, TimestampMixin):
    """نوع الخصم في نموذج 41 — codes 1..6."""
    __tablename__ = "wht_deduction_types"

    id = Column(Integer, primary_key=True)
    code = Column(Integer, nullable=False, unique=True)
    name_ar = Column(String(200), nullable=False)
    default_rate = Column(Numeric(5, 2), nullable=True)


# ======================================================================
# Company-scoped records
# ======================================================================
class WhtDeduction(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """خصم وإضافة مخصوم من مورد — صف واحد في نموذج 41.

    Created from a supplier purchase/payment that withholds tax, and only
    editable while the period is not submitted. `withheld_amount` is always
    computed on the amount before VAT.
    """
    __tablename__ = "wht_deductions"

    id = Column(Integer, primary_key=True)
    party_id = Column(Integer, ForeignKey("suppliers.id"), nullable=True, index=True)
    payee_tax_reg_no = Column(String(20), nullable=True)
    # نسخة الرقم القومي المخزّنة لنموذج 41 — مشفّرة (Phase A).
    payee_national_id = Column(
        EncryptedString("wht_deductions", "payee_national_id"), nullable=True)
    payee_name = Column(String(200), nullable=True)
    payee_address = Column(String(255), nullable=True)
    # مصدر الصف: 'payment' (سند صرف — السلوك الجديد) أو 'purchase' (فواتير
    # قديمة كانت تُخصم وقت الفاتورة). العمود بيحل تعارض الأرقام بين الجدولين
    # في القيد الفريد uq_wht_source_per_company.
    source_kind = Column(String(20), nullable=False, default="purchase")
    tax_office_name = Column(String(150), nullable=True)
    tax_office_code = Column(String(20), nullable=True)
    transaction_date = Column(Date, nullable=False, index=True)
    transaction_nature_code = Column(Integer, nullable=True)   # 1..20
    gross_amount = Column(Numeric(18, 2), nullable=False, default=0)
    deduction_type_code = Column(Integer, nullable=True)       # 1..6
    deducted_date = Column(Date, nullable=True)
    net_amount = Column(Numeric(18, 2), nullable=True)
    rate_pct = Column(Numeric(5, 2), nullable=False, default=0)
    withheld_amount = Column(Numeric(18, 2), nullable=False, default=0)
    source_document_id = Column(Integer, nullable=True)          # purchase invoice id
    journal_entry_id = Column(Integer, ForeignKey("journal_entries.id"), nullable=True)
    period = Column(String(7), nullable=False, index=True)      # YYYY-MM
    status = Column(String(20), nullable=False, default="draft")  # draft / submitted

    __table_args__ = (
        UniqueConstraint("company_id", "source_document_id", name="uq_wht_source_per_company"),
    )


class WhtRate(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """نسب الخصم والإضافة لكل شركة (قابلة للتعديل من الإعدادات).

    البند 5 في مواصفة المالك بيقول إن النسب دي ما تكونش مكتوبة في الكود:
    فيه قيم افتراضية (توريدات 1% / خدمات 3% / استشارات 5%) بتتزرع مرة واحدة
    لكل شركة، والمالك يقدر يعدّلها بعد كده. راجع نوع التعامل «خدمة»
    مع المحاسب قبل تغيير أي نسبة.
    """
    __tablename__ = "wht_rates"

    id = Column(Integer, primary_key=True)
    kind = Column(String(20), nullable=False, index=True)  # supply / service / consult
    label_ar = Column(String(100), nullable=False)
    rate_pct = Column(Numeric(5, 2), nullable=False, default=0)

    __table_args__ = (
        UniqueConstraint("company_id", "kind", name="uq_wht_rate_kind_per_company"),
    )


class TaxReturnExport(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """One generated file, kept so it can be re-downloaded and compared with
    what was actually filed."""
    __tablename__ = "tax_return_exports"

    id = Column(Integer, primary_key=True)
    return_key = Column(String(30), nullable=False, index=True)  # vat-sales / vat-purchases / wht-41 / payroll
    period = Column(String(7), nullable=False, index=True)
    file_name = Column(String(200), nullable=False)
    row_count = Column(Integer, nullable=False, default=0)
    total_net = Column(Numeric(18, 2), nullable=False, default=0)
    total_tax = Column(Numeric(18, 2), nullable=False, default=0)
    fill_computed = Column(Boolean, default=False, nullable=False)
    created_by = Column(Integer, ForeignKey("users.id"), nullable=True)
    content = Column(LargeBinary, nullable=True)


class TaxPeriodLock(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    """«تم التقديم» — locks a return period (changes via notes, never in place)."""
    __tablename__ = "tax_period_locks"

    id = Column(Integer, primary_key=True)
    return_key = Column(String(30), nullable=False, index=True)
    period = Column(String(7), nullable=False, index=True)
    status = Column(String(20), nullable=False, default="submitted")
    submitted_by = Column(Integer, ForeignKey("users.id"), nullable=True)
    unlocked_by = Column(Integer, ForeignKey("users.id"), nullable=True)

    __table_args__ = (
        UniqueConstraint("company_id", "return_key", "period", name="uq_lock_return_period"),
    )
