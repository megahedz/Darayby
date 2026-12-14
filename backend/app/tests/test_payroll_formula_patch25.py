"""تصحيح معادلة ضريبة المرتبات + أساس الخصم والإضافة (قرار المالك 14/12/2026).

1) الضريبة الشهرية كانت بتصفّر من الشهر التاني: الكود كان بيطرح إجمالي اللي
   اتخصم في السنة من حصة شهر واحد. بقت تسوية تراكمية: الالتزام السنوي على
   الوعاء المتراكم × الشهور المنقضية ÷ 12، ناقص اللي اتخصم فعلًا.
2) إلغاء الشرائح الأدنى لصافي الدخل السنوي فوق 600,000 جنيه (المادة 8 من
   قانون 91/2005 كما استُبدلت بالقانون 7/2024).
3) أساس الخصم والإضافة = الصافي قبل ض.ق.م، مش المبلغ شامل الضريبة.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal

import pytest
from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.main import app
from app.models import Customer, Supplier
from app.models.accounts import SystemAccountCode
from app.accounting.payroll import (
    DEFAULT_BRACKETS, annual_tax, calc_line, get_settings, ytd_tax,
    ytd_taxable, months_elapsed,
)
from app.accounting.reports import general_ledger
from app.accounting.transactions import (
    record_purchase, record_supplier_payment, record_customer_payment,
    record_sale,
)
from app.models.payroll import Employee, PayrollRun
from app.models.tax import WhtDeduction

client = TestClient(app)


def _setup(phone: str = "01000000077"):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مالك المعادلة",
                                          "phone": phone,
                                          "email": f"{phone}@example.com",
                                          "password": "secret123"})
    token = client.post("/auth/login",
                        data={"username": phone, "password": "secret123"}
                        ).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة المعادلة"},
                      headers=headers).json()["id"]
    return headers, cid


def _employee(db, cid, **kwargs):
    defaults = dict(company_id=cid, full_name="موظف المعادلة",
                    nationality_code="01", national_id="29001010101234",
                    tax_treatment_code="01", uhi_status="01", insurance_no="123456")
    defaults.update(kwargs)
    emp = Employee(**defaults)
    db.add(emp)
    db.flush()
    return emp


def _items(amount: str):
    return [{"name_ar": "أجر أساسي", "kind": "earning", "amount": Decimal(amount),
             "taxable": True, "insurable": True, "column_code": "AB"}]


# ------------------------------------------------- 1) الضريبة الشهرية
def test_monthly_tax_does_not_collapse_to_zero_in_month_two():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        first = calc_line(settings, employee=emp, items=_items("10000"))
        assert first["tax"] == Decimal("592.50")
        # الشهر التاني: نفس الوعاء اتخصم مرة واحدة، والشهور المنقضية 2.
        second = calc_line(settings, employee=emp, items=_items("10000"),
                           ytd_tax_before=first["tax"],
                           ytd_taxable_before=first["taxable"],
                           months_elapsed=2)
        assert second["tax"] == Decimal("592.50")
        # الشهر السادس كمان — مفيش تصفير.
        sixth = calc_line(settings, employee=emp, items=_items("10000"),
                          ytd_tax_before=first["tax"] * 5,
                          ytd_taxable_before=first["taxable"] * 5,
                          months_elapsed=6)
        assert sixth["tax"] == Decimal("592.50")


def test_cumulative_method_catches_up_after_an_under_withheld_month():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        # شهر أول مااتخصمش فيه حاجة (إجازة/خطأ): الشهر التاني لازم يعوّض.
        catch_up = calc_line(settings, employee=emp, items=_items("10000"),
                             ytd_tax_before=Decimal("0"),
                             ytd_taxable_before=Decimal("8900"),
                             months_elapsed=2)
        assert catch_up["tax"] == Decimal("1185.00")   # 592.50 × 2


def test_a_raise_mid_year_is_reconciled_in_the_same_month():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        # 6 شهور على 8,900 وعاء، والشهر السابع بقى 17,900.
        july = calc_line(settings, employee=emp, items=_items("20000"),
                         ytd_tax_before=Decimal("592.50") * 6,
                         ytd_taxable_before=Decimal("8900") * 6,
                         months_elapsed=7)
        # الوعاء المتراكم = 8,900 × 6 + 18,163 = 71,563 ÷ 7 × 12 = 122,679.43
        # − 20,000 إعفاء = 102,679.43 → ضريبة سنوية 10,285.89 → حتى يوليو
        # 6,000.10 − 3,555 = 2,445.10
        assert july["tax"] == Decimal("2445.10")


# --------------------------------- 2) إلغاء الشرائح الأدنى فوق 600 ألف
@pytest.mark.parametrize("income,expected", [
    ("600000", "124750.00"),     # الحد: الشرائح العادية
    ("650000", "141250.00"),     # 78,750 + 25% لما زاد على 400,000
    ("700000", "153750.00"),
    ("750000", "169000.00"),     # 81,500 + 25% لما زاد على 400,000
    ("850000", "197500.00"),     # 85,000 + 25% لما زاد على 400,000
    ("1000000", "240000.00"),    # 90,000 + 25% لما زاد على 400,000
    ("1200000", "290000.00"),
    ("1500000", "382500.00"),    # 300,000 + 27.5% لما زاد على 1,200,000
])
def test_bracket_phase_out_above_600k(income, expected):
    assert annual_tax(Decimal(income), DEFAULT_BRACKETS) == Decimal(expected)


def test_phase_out_does_not_change_a_low_salary():
    # 8,900 شهريًا → 86,800 سنويًا، أقل من 600 ألف: نفس حساب الشرائح العادي.
    assert annual_tax(Decimal("86800"), DEFAULT_BRACKETS) == Decimal("7110.00")


def test_high_salary_line_uses_the_phase_out():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        calc = calc_line(settings, employee=emp, items=_items("85000"))
        # التأمينات 11% × 16,700 (الحد الأقصى) = 1,837 → الوعاء 83,163 شهريًا
        # → 997,956 سنويًا − 20,000 = 977,956 → شريحة 900,001–1,200,000:
        # 400,000 × 22.5% (90,000) + 577,956 × 25% (144,489) = 234,489
        assert calc["annual_tax"] == Decimal("234489.00")
        assert calc["tax"] == Decimal("19540.75")


# ----------------------------- 3) أساس الخصم = الصافي قبل ض.ق.م
def _balance(db, cid, code):
    return general_ledger(db, cid, code)["closing_balance"]


def test_supplier_payment_linked_to_an_invoice_withholds_on_the_net():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد الفاتورة", tax_reg_no="987654321")
        db.add(supplier)
        db.flush()
        invoice = record_purchase(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            is_credit=True, supplier_id=supplier.id, vat_amount=Decimal("140"),
            withholding_kind="supply")
        db.flush()
        payment = record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1140"),
            supplier_id=supplier.id, withholding_kind="supply",
            invoice_id=invoice.id)
        db.commit()
        # 1% على 1,000 الصافي — مش 11.40 على 1,140.
        row = db.query(WhtDeduction).filter(
            WhtDeduction.source_document_id == payment.id).one()
        assert row.gross_amount == Decimal("1000.00")
        assert row.withheld_amount == Decimal("10.00")
        assert _balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_PAYABLE.value) == Decimal("10.00")


def test_partial_supplier_payment_prorates_the_net_base():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد جزئي", tax_reg_no="987654322")
        db.add(supplier)
        db.flush()
        invoice = record_purchase(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            is_credit=True, supplier_id=supplier.id, vat_amount=Decimal("140"),
            withholding_kind="supply")
        db.flush()
        payment = record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("570"),
            supplier_id=supplier.id, withholding_kind="supply",
            invoice_id=invoice.id)
        db.commit()
        row = db.query(WhtDeduction).filter(
            WhtDeduction.source_document_id == payment.id).one()
        assert row.gross_amount == Decimal("500.00")     # نصف الصافي
        assert row.withheld_amount == Decimal("5.00")


def test_customer_payment_withholds_on_the_net_not_the_vat_total():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل الفاتورة")
        db.add(customer)
        db.flush()
        invoice = record_sale(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("2000"),
            is_credit=True, customer_id=customer.id, vat_amount=Decimal("280"),
            withholding_kind="service")
        db.flush()
        record_customer_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("2280"),
            customer_id=customer.id, withholding_kind="service",
            invoice_id=invoice.id)
        db.commit()
        # 3% على 2,000 = 60 (مش 68.40 على 2,280).
        assert _balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_RECEIVABLE.value) == Decimal("60.00")


def test_an_explicit_base_still_wins_and_cannot_exceed_the_payment():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل يدوي")
        db.add(customer)
        db.flush()
        record_customer_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            customer_id=customer.id, withholding_kind="supply",
            withholding_base=Decimal("800"))
        db.commit()
        assert _balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_RECEIVABLE.value) == Decimal("8.00")

        from app.accounting.engine import AccountingError
        with pytest.raises(AccountingError):
            record_customer_payment(
                db, company_id=cid, entry_date=date.today(), amount=Decimal("500"),
                customer_id=customer.id, withholding_kind="supply",
                withholding_base=Decimal("800"))


# ------------------------------------------- 4) من أول الشهر للتاني بالـAPI
def _api_employee(cid, headers, salary="10000"):
    return client.post(f"/companies/{cid}/employees", headers=headers, json={
        "full_name": "موظف الشهرين", "nationality_code": "01",
        "national_id": "29001010101234", "tax_treatment_code": "01",
        "uhi_status": "01", "insurance_no": "123456",
        "components": [{"name_ar": "أجر أساسي", "kind": "earning",
                        "column_code": "AB", "amount": salary}],
    })


def _run_tax(cid, headers, period):
    created = client.post(f"/companies/{cid}/payroll/runs",
                          params={"period": period}, headers=headers)
    assert created.status_code == 200, created.text
    run_id = created.json()["id"]
    detail = client.get(f"/companies/{cid}/payroll/runs/{run_id}", headers=headers).json()
    return run_id, Decimal(detail["lines"][0]["tax"])


def test_two_consecutive_months_keep_the_same_withholding():
    headers, cid = _setup()
    assert _api_employee(cid, headers).status_code == 200

    jan_id, jan_tax = _run_tax(cid, headers, "2026-01")
    assert jan_tax == Decimal("592.50")
    approved = client.post(f"/companies/{cid}/payroll/runs/{jan_id}/approve", headers=headers)
    assert approved.status_code == 200, approved.text

    feb_id, feb_tax = _run_tax(cid, headers, "2026-02")
    assert feb_tax == Decimal("592.50")     # قبل التصحيح كان بيطلع صفر

    approved = client.post(f"/companies/{cid}/payroll/runs/{feb_id}/approve", headers=headers)
    assert approved.status_code == 200, approved.text

    with SessionLocal() as db:
        emp_id = db.query(Employee).filter(Employee.company_id == cid).one().id
        assert ytd_tax(db, cid, emp_id, 2026, "2026-03") == Decimal("1185.00")
        assert ytd_taxable(db, cid, emp_id, 2026, "2026-03") == Decimal("17800.00")
        assert months_elapsed(db, cid, emp_id, 2026, "2026-03") == 3

    mar_id, mar_tax = _run_tax(cid, headers, "2026-03")
    assert mar_tax == Decimal("592.50")
