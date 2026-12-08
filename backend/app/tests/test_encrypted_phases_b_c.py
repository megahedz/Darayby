"""المرحلة B (مبالغ المرتبات) والمرحلة C (بيانات البنوك) عبر الـORM.

المطلوب إثباته:
  * المبالغ بتتخزن ciphertext، وبايثون بيشوف `Decimal` قابل للحساب؛
  * إجماليات `payroll_runs` **غير** مشفّرة (قرار معتمد)؛
  * `ytd_tax` (الاستعلام الوحيد على عمود مبلغ) لسه بيرجّع رقمًا؛
  * بيانات البنوك (حساب الموظف/المورد/الشركة + IBAN) مشفّرة؛
  * الكتابة بدون مفتاح في الإنتاج بترفض، ما بتخزّنش نصًا صريحًا.
"""
import os
from decimal import Decimal

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import pytest
from sqlalchemy import text
from sqlalchemy.exc import StatementError

from app import crypto
from app.accounting.payroll import ytd_tax
from app.models import Base
from app.models.base import SessionLocal, engine
from app.models.company import Company
from app.models.operations import BankAccount
from app.models.parties import Supplier
from app.models.payroll import (
    Employee, EmployeeSalaryComponent, PayrollLine, PayrollLineItem, PayrollRun,
)


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    crypto._derive.cache_clear()
    yield


def _raw(table: str, column: str, row_id: int):
    with engine.connect() as conn:
        return conn.execute(
            text(f"SELECT {column} FROM {table} WHERE id = :id"), {"id": row_id}
        ).scalar_one()


def _seed_payroll(tax: str = "120.50"):
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        emp = Employee(company_id=company.id, full_name="موظف")
        db.add(emp)
        db.flush()
        component = EmployeeSalaryComponent(
            employee_id=emp.id, name_ar="أساسي", amount=Decimal("5000.00"))
        run = PayrollRun(company_id=company.id, period="2024-01", status="approved",
                         gross_total=Decimal("6000.00"), net_total=Decimal("5000.00"),
                         tax_total=Decimal(tax))
        db.add_all([component, run])
        db.flush()
        line = PayrollLine(
            run_id=run.id, employee_id=emp.id, gross=Decimal("6000.00"),
            insurable_wage=Decimal("6000.00"), employee_si=Decimal("660.00"),
            employer_si=Decimal("1125.00"), taxable=Decimal("5340.00"),
            tax=Decimal(tax), net_pay=Decimal("5000.00"),
            breakdown='{"tax": "120.50", "net_pay": "5000.00"}',
        )
        db.add(line)
        db.flush()
        item = PayrollLineItem(line_id=line.id, name_ar="بدل", amount=Decimal("1000.00"))
        db.add(item)
        db.commit()
        ids = {
            "company": company.id, "employee": emp.id, "component": component.id,
            "run": run.id, "line": line.id, "item": item.id,
        }
    return ids


def test_payroll_amounts_are_ciphertext_and_still_decimal():
    ids = _seed_payroll()
    for table, column, row_id in (
        ("payroll_lines", "gross", ids["line"]),
        ("payroll_lines", "tax", ids["line"]),
        ("payroll_lines", "net_pay", ids["line"]),
        ("payroll_lines", "breakdown", ids["line"]),
        ("payroll_line_items", "amount", ids["item"]),
        ("employee_salary_components", "amount", ids["component"]),
    ):
        stored = _raw(table, column, row_id)
        assert str(stored).startswith("enc:v1:"), f"{table}.{column} اتخزن صريحًا"
        assert "6000.00" not in str(stored)

    with SessionLocal() as db:
        line = db.get(PayrollLine, ids["line"])
        assert line.gross == Decimal("6000.00")
        assert line.tax == Decimal("120.50")
        assert isinstance(line.net_pay, Decimal)
        # الجمع والضرب زي الأول — الحسابات ما اتكسرتش.
        assert line.gross - line.tax == Decimal("5879.50")
        assert line.net_pay * 2 == Decimal("10000.00")
        assert '"net_pay"' in line.breakdown
        item = db.get(PayrollLineItem, ids["item"])
        assert item.amount == Decimal("1000.00")


def test_payroll_run_totals_stay_plaintext():
    """قرار معتمد: إجماليات الكشف مش مشفّرة (مصدرها القيود)."""
    ids = _seed_payroll()
    assert _raw("payroll_runs", "tax_total", ids["run"]) == Decimal("120.50")
    assert not str(_raw("payroll_runs", "net_total", ids["run"])).startswith("enc:v1:")


def test_ytd_tax_still_returns_a_number():
    ids = _seed_payroll(tax="120.50")
    with SessionLocal() as db:
        assert ytd_tax(db, ids["company"], ids["employee"], 2024, "2024-03") == Decimal("120.50")
        # شهر لاحق لنفس الفترة مش داخل في «قبل».
        assert ytd_tax(db, ids["company"], ids["employee"], 2024, "2024-01") == Decimal("0.00")


def test_bank_fields_are_encrypted_phase_c():
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        emp = Employee(company_id=company.id, full_name="موظف",
                       bank_account="EG380019000500000000263180002")
        supplier = Supplier(company_id=company.id, name="مورد",
                            bank_details="بنك مصر — 100200300")
        bank = BankAccount(company_id=company.id, name="بنك مصر",
                           account_number="100200300", iban="EG380019000500000000263")
        db.add_all([emp, supplier, bank])
        db.commit()
        bank_id, emp_id, supplier_id = bank.id, emp.id, supplier.id

    for table, column, row_id, secret in (
        ("employees", "bank_account", emp_id, "263180002"),
        ("suppliers", "bank_details", supplier_id, "100200300"),
        ("bank_accounts", "account_number", bank_id, "100200300"),
        ("bank_accounts", "iban", bank_id, "EG3800190005"),
    ):
        stored = _raw(table, column, row_id)
        assert str(stored).startswith("enc:v1:"), f"{table}.{column} لسه صريحًا"
        assert secret not in str(stored)

    with SessionLocal() as db:
        assert db.get(BankAccount, bank_id).iban == "EG380019000500000000263"
        assert db.get(Supplier, supplier_id).bank_details == "بنك مصر — 100200300"
        assert db.get(Employee, emp_id).bank_account.startswith("EG380019")


def test_production_refuses_plaintext_payroll_amount_without_key(monkeypatch):
    monkeypatch.setenv("HESABATAK_ENV", "production")
    monkeypatch.delenv("APP_MASTER_KEY")
    crypto._derive.cache_clear()
    with SessionLocal() as db:
        company = Company(name="شركة")
        db.add(company)
        db.flush()
        emp = Employee(company_id=company.id, full_name="موظف")
        db.add(emp)
        db.flush()
        run = PayrollRun(company_id=company.id, period="2024-02")
        db.add(run)
        db.flush()
        db.add(PayrollLine(run_id=run.id, employee_id=emp.id, gross=Decimal("10.00")))
        with pytest.raises(StatementError) as caught:
            db.commit()
        assert isinstance(caught.value.orig, crypto.CryptoError)
        db.rollback()
    with engine.connect() as conn:
        assert conn.execute(text("SELECT COUNT(*) FROM payroll_lines")).scalar_one() == 0


def test_encrypted_fields_registry_covers_b_and_c():
    from app.encrypted_fields import PHASE_ORDER, PHASES, all_fields

    assert PHASE_ORDER == ("ids", "salaries", "bank")
    names = {(f.table, f.column) for f in all_fields()}
    assert ("payroll_lines", "net_pay") in names
    assert ("payroll_lines", "breakdown") in names
    assert ("employee_salary_components", "amount") in names
    assert ("payroll_line_items", "amount") in names
    assert ("bank_accounts", "iban") in names
    assert ("employees", "bank_account") in names
    assert ("suppliers", "bank_details") in names
    # إجماليات الكشف مستثناة صراحةً.
    assert not any(f.table == "payroll_runs" for f in PHASES["salaries"])
