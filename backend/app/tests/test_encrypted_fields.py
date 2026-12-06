"""الأعمدة المشفّرة عبر الـORM: القاعدة فيها ciphertext، وبايثون بيشوف نصًا عاديًا."""
import os
from datetime import date

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import pytest
from sqlalchemy import text
from sqlalchemy.exc import StatementError

from app import crypto
from app.accounting.tax_returns import _party_fields
from app.models import Base
from app.models.base import SessionLocal, engine
from app.models.company import Company
from app.models.parties import Customer, Supplier
from app.models.payroll import Employee
from app.models.tax import WhtDeduction

NATIONAL_ID = "29001011234567"
PASSPORT = "A12345678"


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    crypto._derive.cache_clear()
    yield


def _raw(table: str, column: str, row_id: int) -> str:
    with engine.connect() as conn:
        return conn.execute(
            text(f"SELECT {column} FROM {table} WHERE id = :id"), {"id": row_id}
        ).scalar_one()


def test_employee_identity_is_ciphertext_at_rest():
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        emp = Employee(
            company_id=company.id, full_name="موظف",
            national_id=NATIONAL_ID, passport_no=PASSPORT, phone="01000000000",
        )
        db.add(emp)
        db.commit()
        emp_id = emp.id

    stored = _raw("employees", "national_id", emp_id)
    assert stored.startswith("enc:v1:")
    assert NATIONAL_ID not in stored
    assert PASSPORT not in _raw("employees", "passport_no", emp_id)
    assert "01000000000" not in _raw("employees", "phone", emp_id)

    with SessionLocal() as db:
        emp = db.query(Employee).filter(Employee.id == emp_id).one()
        assert emp.national_id == NATIONAL_ID
        assert emp.passport_no == PASSPORT
        assert emp.phone == "01000000000"
        # فحص 14 رقمًا (تُحسب على القيمة المفكوكة) لسه شغال.
        assert len(emp.national_id) == 14 and emp.national_id.isdigit()


def test_legacy_plaintext_rows_are_readable_before_migration():
    """صف قديم مكتوب نصًا صريحًا (قبل الترحيل) لازم يتقرأ عادي."""
    with SessionLocal() as db:
        company = Company(name="شركة قديمة")
        db.add(company)
        db.flush()
        emp = Employee(company_id=company.id, full_name="قديم", national_id="111")
        db.add(emp)
        db.commit()
        emp_id = emp.id
    # نحاكي القاعدة قبل الترحيل: نكتب النص الصريح بـSQL خام.
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE employees SET national_id = :v WHERE id = :id"),
            {"v": NATIONAL_ID, "id": emp_id},
        )
    with SessionLocal() as db:
        assert db.query(Employee).filter(Employee.id == emp_id).one().national_id == NATIONAL_ID


def test_party_and_withholding_identity_are_encrypted_and_reports_see_plaintext():
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        customer = Customer(company_id=company.id, name="عميل", national_id_or_passport=NATIONAL_ID)
        supplier = Supplier(company_id=company.id, name="مورد", national_id_or_passport=PASSPORT)
        wht = WhtDeduction(
            company_id=company.id, payee_national_id=NATIONAL_ID,
            transaction_date=date(2024, 1, 1), period="2024-01",
        )
        db.add_all([customer, supplier, wht])
        db.commit()
        customer_id, supplier_id, wht_id = customer.id, supplier.id, wht.id
        # تقرير الإقرار (نموذج مستندات المبيعات) بياخد القيمة صريحة.
        assert _party_fields(customer, None)[3] == NATIONAL_ID
        assert _party_fields(supplier, None)[3] == PASSPORT

    for table, column, row_id, value in (
        ("customers", "national_id_or_passport", customer_id, NATIONAL_ID),
        ("suppliers", "national_id_or_passport", supplier_id, PASSPORT),
        ("wht_deductions", "payee_national_id", wht_id, NATIONAL_ID),
    ):
        stored = _raw(table, column, row_id)
        assert stored.startswith("enc:v1:"), f"{table}.{column} اتخزن نصًا صريحًا"
        assert value not in stored


def test_production_refuses_plaintext_write_without_key(monkeypatch):
    """بدون مفتاح، كتابة رقم قومي بترفع خطأ — ما تتخزنش نصًا صريحًا أبدًا."""
    monkeypatch.setenv("HESABATAK_ENV", "production")
    monkeypatch.delenv("APP_MASTER_KEY")
    crypto._derive.cache_clear()
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        db.add(Employee(company_id=company.id, full_name="موظف", national_id=NATIONAL_ID))
        # SQLAlchemy بيلفّ خطأ الـtype في StatementError؛ الأصل لازم يكون
        # خطأ تشفير (مفتاح ناقص) — مش كتابة ناجحة بنص صريح.
        with pytest.raises(StatementError) as caught:
            db.commit()
        assert isinstance(caught.value.orig, crypto.CryptoError)
        db.rollback()
    with engine.connect() as conn:
        count = conn.execute(
            text("SELECT COUNT(*) FROM employees WHERE national_id IS NOT NULL")
        ).scalar_one()
    assert count == 0


def test_production_startup_refuses_without_key(monkeypatch):
    """الإنتاج ما يقلعش بدون APP_MASTER_KEY — حتى قبل وجود أي صف مشفّر."""
    from app.main import _require_field_encryption_key

    monkeypatch.setenv("HESABATAK_ENV", "production")
    monkeypatch.delenv("APP_MASTER_KEY")
    crypto._derive.cache_clear()
    with pytest.raises(RuntimeError) as caught:
        _require_field_encryption_key()
    assert "APP_MASTER_KEY" in str(caught.value)

    # وبمفتاح صالح: الإقلاع بيكمل ويطبع معرّف المفتاح فقط.
    monkeypatch.setenv("APP_MASTER_KEY", crypto.generate_master_key())
    crypto._derive.cache_clear()
    assert _require_field_encryption_key() is None


def test_rewriting_an_encrypted_value_does_not_double_encrypt():
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        emp = Employee(company_id=company.id, full_name="موظف", national_id=NATIONAL_ID)
        db.add(emp)
        db.commit()
        emp_id = emp.id
    with engine.begin() as conn:
        sealed = conn.execute(
            text("SELECT national_id FROM employees WHERE id = :id"), {"id": emp_id}
        ).scalar_one()
    # إعادة كتابة ciphertext نفسه (مثل استرجاع نسخة) تفضل مقروءة.
    with SessionLocal() as db:
        emp = db.query(Employee).filter(Employee.id == emp_id).one()
        emp.national_id = sealed
        db.commit()
    with SessionLocal() as db:
        assert db.query(Employee).filter(Employee.id == emp_id).one().national_id == NATIONAL_ID
    with engine.connect() as conn:
        again = conn.execute(
            text("SELECT national_id FROM employees WHERE id = :id"), {"id": emp_id}
        ).scalar_one()
    assert again == sealed
