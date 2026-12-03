"""موردون بدون فاتورة ضريبية + تقرير المصروفات غير المؤيدة (Patch 1 §B).

يغطي: ظهور المورد الجديد فورًا في القائمة (الباج)، ترحيل مشتريات المورد
«بدون فاتورة» على حساب الدور UNDOCUMENTED_EXPENSE مع لقطة tax_deductible،
منع تسجيل ض.ق.م على هذه المستندات، استبعادها من إقرار المشتريات، دخولها
نموذج 41 عند وجود خصم وإضافة، وتطابق إجمالي التقرير مع القيود.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal

from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.main import app
from app.models import Supplier
from app.models.journal import JournalEntry, JournalEntryLine
from app.models.accounts import Account
from app.accounting.transactions import record_purchase
from app.accounting.tax_returns import vat_preview, wht_preview

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")
TODAY = date.today()


def _setup(phone: str = "01000000077"):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مالك الاختبار",
                                          "phone": phone,
                                          "email": f"{phone}@example.com",
                                          "password": "secret123"})
    token = client.post("/auth/login", data={"username": phone, "password": "secret123"}
                        ).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة الاختبار"},
                      headers=headers).json()["id"]
    return headers, cid


def _supplier(cid, headers, name="كشف حساب", kind="no_invoice"):
    res = client.post(f"/companies/{cid}/suppliers", headers=headers,
                      params={"name": name, "supplier_kind": kind})
    assert res.status_code == 200, res.text
    return res.json()["id"]


# ------------------------------------------------------------------ الباج
def test_created_supplier_appears_in_the_supplier_list_immediately():
    headers, cid = _setup()
    before = client.get(f"/companies/{cid}/suppliers", headers=headers).json()
    assert before == []
    sid = _supplier(cid, headers, name="مورد جديد", kind="registered")
    after = client.get(f"/companies/{cid}/suppliers", headers=headers).json()
    assert any(s["id"] == sid for s in after)
    assert after[0]["supplier_kind"] == "registered"


def test_no_invoice_supplier_hides_its_tax_numbers():
    headers, cid = _setup()
    res = client.post(f"/companies/{cid}/suppliers", headers=headers,
                      params={"name": "بدون فاتورة", "supplier_kind": "no_invoice",
                              "tax_reg_no": "123456789"})
    assert res.status_code == 200, res.text
    row = client.get(f"/companies/{cid}/suppliers", headers=headers).json()[0]
    assert row["tax_reg_no"] is None
    assert row["supplier_kind"] == "no_invoice"


# ------------------------------------------------------------- الترحيل
def test_no_invoice_purchase_posts_undocumented_expense_and_flags_it():
    headers, cid = _setup()
    sid = _supplier(cid, headers)
    with SessionLocal() as db:
        inv = record_purchase(db, company_id=cid, entry_date=TODAY,
                              amount=Decimal("1250.00"), is_credit=False,
                              method="cash", supplier_id=sid)
        entry_id = inv.journal_entry_id
        db.commit()

    with SessionLocal() as db:
        lines = (db.query(JournalEntryLine)
                 .filter(JournalEntryLine.journal_entry_id == entry_id).all())
        assert sum(l.debit for l in lines) == sum(l.credit for l in lines) == Decimal("1250.00")
        expense = [l for l in lines if l.debit > 0][0]
        account = db.get(Account, expense.account_id)
        assert account.system_role == "UNDOCUMENTED_EXPENSE"
        assert expense.tax_deductible is False
        roles = {db.get(Account, l.account_id).system_role for l in lines}
        assert "VAT_INPUT" not in roles


def test_vat_is_refused_on_a_no_invoice_purchase():
    headers, cid = _setup()
    sid = _supplier(cid, headers)
    with SessionLocal() as db:
        try:
            record_purchase(db, company_id=cid, entry_date=TODAY,
                            amount=Decimal("1000.00"), is_credit=False,
                            method="cash", supplier_id=sid,
                            vat_amount=Decimal("140.00"))
        except ValueError as exc:
            assert "بدون فاتورة" in str(exc)
        else:  # pragma: no cover - the test fails if no error was raised
            raise AssertionError("VAT on a no_invoice purchase must be refused")


def test_no_invoice_purchase_never_enters_the_vat_purchases_return():
    headers, cid = _setup()
    sid = _supplier(cid, headers)
    with SessionLocal() as db:
        record_purchase(db, company_id=cid, entry_date=TODAY,
                        amount=Decimal("800.00"), is_credit=False,
                        method="cash", supplier_id=sid)
        db.commit()
        preview = vat_preview(db, cid, CURRENT, "vat-purchases")
    assert preview["rows"] == []
    assert preview["totals"]["tax"] == Decimal("0.00")


def test_withholding_on_a_no_invoice_payment_still_reaches_form_41():
    headers, cid = _setup()
    sid = _supplier(cid, headers, name="مقاول بدون فاتورة")
    with SessionLocal() as db:
        record_purchase(db, company_id=cid, entry_date=TODAY,
                        amount=Decimal("10000.00"), is_credit=False,
                        method="cash", supplier_id=sid,
                        withholding_kind="service",
                        tax={"wht_nature_code": 1, "wht_deduction_type_code": 1})
        db.commit()
        preview = wht_preview(db, cid, CURRENT)
    assert preview["totals"]["withheld"] == Decimal("300.00")
    assert any(v["level"] == "warning" and "بدون فاتورة" in v["message"]
               for v in preview["validations"])


# --------------------------------------------------------------- التقرير
def test_report_totals_equal_the_journal_lines():
    headers, cid = _setup()
    sid = _supplier(cid, headers, name="كشف حساب")
    with SessionLocal() as db:
        record_purchase(db, company_id=cid, entry_date=TODAY,
                        amount=Decimal("400.00"), is_credit=False,
                        method="cash", supplier_id=sid)
        record_purchase(db, company_id=cid, entry_date=TODAY,
                        amount=Decimal("600.00"), is_credit=False,
                        method="bank", supplier_id=sid)
        db.commit()
        debit_total = (
            db.query(JournalEntryLine)
            .join(Account, Account.id == JournalEntryLine.account_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(JournalEntry.company_id == cid,
                    Account.system_role == "UNDOCUMENTED_EXPENSE")
            .all()
        )
        assert sum(l.debit for l in debit_total) == Decimal("1000.00")

    res = client.get(f"/companies/{cid}/reports/undocumented-expenses",
                     headers=headers, params={"period": "month"})
    assert res.status_code == 200, res.text
    body = res.json()
    assert body["total"] == "1000.00"
    assert len(body["rows"]) == 2
    assert body["by_supplier"][0]["name"] == "كشف حساب"
    assert body["by_supplier"][0]["amount"] == "1000.00"
    assert "غير القابلة للخصم" in body["note"]


def test_report_excludes_registered_suppliers():
    headers, cid = _setup()
    reg = _supplier(cid, headers, name="مورد مسجل", kind="registered")
    with SessionLocal() as db:
        record_purchase(db, company_id=cid, entry_date=TODAY,
                        amount=Decimal("500.00"), is_credit=False,
                        method="cash", supplier_id=reg)
        db.commit()
    res = client.get(f"/companies/{cid}/reports/undocumented-expenses",
                     headers=headers, params={"period": "month"})
    assert res.json()["rows"] == []
    assert res.json()["total"] == "0.00"
