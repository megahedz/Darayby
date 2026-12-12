from sqlalchemy import Column, Integer, String, Numeric, Text, Boolean
from .base import Base, SyncableMixin, TimestampMixin, CompanyScopedMixin
from .encrypted_types import EncryptedString


class Customer(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    __tablename__ = "customers"

    id = Column(Integer, primary_key=True)
    name = Column(String(150), nullable=False)
    phone = Column(String(30), nullable=True)
    address = Column(String(255), nullable=True)
    country = Column(String(80), nullable=True)
    tax_id = Column(String(50), nullable=True)
    # بيانات الإقرارات الضريبية (نموذج مستندات المبيعات).
    tax_reg_no = Column(String(20), nullable=True)          # 9 digits when present
    tax_file_no = Column(String(30), nullable=True)         # رقم الملف الضريبي
    # Phase A: رقم الهوية/الجواز مشفّر على مستوى العمود.
    national_id_or_passport = Column(
        EncryptedString("customers", "national_id_or_passport"), nullable=True)
    is_foreign = Column(Boolean, nullable=False, default=False)
    opening_balance = Column(Numeric(18, 2), nullable=False, default=0)  # what they owed before day 1
    credit_limit = Column(Numeric(18, 2), nullable=True)
    payment_term_days = Column(Integer, nullable=True)
    party_type = Column(String(10), nullable=False, default="company")  # company / individual
    withholding_deducted = Column(Boolean, nullable=False, default=False)  # يخصم خصم وإضافة
    notes = Column(Text, nullable=True)


class Supplier(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    __tablename__ = "suppliers"

    id = Column(Integer, primary_key=True)
    name = Column(String(150), nullable=False)
    phone = Column(String(30), nullable=True)
    address = Column(String(255), nullable=True)
    country = Column(String(80), nullable=True)
    tax_id = Column(String(50), nullable=True)
    tax_reg_no = Column(String(20), nullable=True)
    tax_file_no = Column(String(30), nullable=True)
    # Phase A: رقم الهوية/الجواز مشفّر على مستوى العمود.
    national_id_or_passport = Column(
        EncryptedString("suppliers", "national_id_or_passport"), nullable=True)
    is_foreign = Column(Boolean, nullable=False, default=False)
    opening_balance = Column(Numeric(18, 2), nullable=False, default=0)
    payment_term_days = Column(Integer, nullable=True)
    party_type = Column(String(10), nullable=False, default="company")
    withholding_deducted = Column(Boolean, nullable=False, default=False)  # نخصم منه خصم وإضافة
    # البند 15.3: استثناءات المورد — أي واحد مفعّل يعني لا نخصم منه.
    applies_advance_payments = Column(Boolean, nullable=False, default=False)
    has_form8 = Column(Boolean, nullable=False, default=False)
    # نوع المورد: registered = مسجل بفاتورة ضريبية، no_invoice = بيع بدون
    # فاتورة (مصروف غير مؤيد بمستند، لا يدخل أي إقرار ضريبي).
    supplier_kind = Column(String(20), nullable=False, default="registered")
    # Phase C: بيانات البنك مشفّرة على مستوى العمود.
    bank_details = Column(EncryptedString("suppliers", "bank_details"), nullable=True)
    activity = Column(String(150), nullable=True)   # نشاط المورد
    notes = Column(Text, nullable=True)
