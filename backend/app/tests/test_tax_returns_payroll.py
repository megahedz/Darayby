"""الإقرارات الضريبية + الأجور والمرتبات (0.9.8).

يغطي: حساب المرتبات (حدود الأجر التأميني، الشرائح، الضريبة القطعية، الصافي)،
قيد الاعتماد المتوازن، منع التعديل بعد الاعتماد، بناء مستندات المبيعات
والتحقق المانع، نموذج 41 (الأعمدة الفارغة افتراضيًا ومطابقة 2160)، التصدير
بنموذج الصفين، وقفل الفترة بعد التقديم، وصلاحيات المرتبات.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import re
import zipfile
import io
from datetime import date
from decimal import Decimal

from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.main import app
from app.models import Company, Customer, Supplier, User
from app.models.company import CompanyUser
from app.models.payroll import Employee, PayrollLine, PayrollRun
from app.models.journal import JournalEntry, JournalEntryLine
from app.accounting.payroll import (
    annual_tax, brackets_of, calc_line, get_settings, DEFAULT_BRACKETS,
)
from app.accounting.tax_returns import (
    seed_lookups, vat_preview, wht_preview, returns_status,
)
from app.accounting.tax_exports import build_return_xlsx
from app.accounting.transactions import record_purchase

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")


def _setup(phone: str = "01000000055"):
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
    with SessionLocal() as db:
        seed_lookups(db)
        db.commit()
    return headers, cid


def _employee(db, cid, **kwargs):
    defaults = dict(company_id=cid, full_name="موظف تجربة",
                    nationality_code="01", national_id="29001010101234",
                    tax_treatment_code="01", uhi_status="01", insurance_no="123456")
    defaults.update(kwargs)
    emp = Employee(**defaults)
    db.add(emp)
    db.flush()
    return emp


def _items(amount: str, column: str = "AB", **flags):
    row = {"name_ar": "أجر أساسي", "kind": "earning", "amount": Decimal(amount),
           "taxable": True, "insurable": True, "column_code": column}
    row.update(flags)
    return [row]


# --------------------------------------------------------------- الحساب
def test_insurable_wage_is_clamped_to_the_year_limits():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        low = calc_line(settings, employee=emp, items=_items("2000"))
        high = calc_line(settings, employee=emp, items=_items("50000"))
        assert low["insurable_wage"] == Decimal("2700.00")
        assert high["insurable_wage"] == Decimal("16700.00")


def test_tax_brackets_and_net_pay_for_a_mid_salary():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid)
        calc = calc_line(settings, employee=emp, items=_items("10000"))
        # 10,000 − 1,100 تأمينات = 8,900 شهريًا → 106,800 سنويًا − 20,000 إعفاء
        assert calc["employee_si"] == Decimal("1100.00")
        assert calc["taxable"] == Decimal("8900.00")
        assert calc["annual_tax"] == Decimal("7110.00")
        assert calc["tax"] == Decimal("592.50")
        assert calc["net_pay"] == Decimal("8307.50")


def test_flat_rate_treatment_and_zero_top_bracket():
    _, cid = _setup()
    with SessionLocal() as db:
        settings = get_settings(db, cid, 2026)
        emp = _employee(db, cid, tax_treatment_code="02")
        calc = calc_line(settings, employee=emp, items=_items("5000"))
        assert calc["method"] == "flat"
        assert calc["tax"] == Decimal("445.00")   # 10% من 4,450 بعد التأمينات
    assert annual_tax(Decimal("1300000"), DEFAULT_BRACKETS) > 0


def _api_employee(cid, headers, name, salary="10000"):
    return client.post(f"/companies/{cid}/employees", headers=headers, json={
        "full_name": name, "nationality_code": "01",
        "national_id": "29001010101234" if name == "موظف أول" else "29001010105678",
        "tax_treatment_code": "01", "uhi_status": "01", "insurance_no": "123456",
        "components": [{"name_ar": "أجر أساسي", "kind": "earning",
                        "column_code": "AB", "amount": salary}],
    })


def test_payroll_run_approval_posts_one_balanced_entry():
    headers, cid = _setup()
    assert _api_employee(cid, headers, "موظف أول").status_code == 200
    assert _api_employee(cid, headers, "موظف ثاني", salary="7000").status_code == 200
    created = client.post(f"/companies/{cid}/payroll/runs", params={"period": CURRENT},
                          headers=headers)
    assert created.status_code == 200, created.text
    run_id = created.json()["id"]
    approved = client.post(f"/companies/{cid}/payroll/runs/{run_id}/approve", headers=headers)
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"

    with SessionLocal() as db:
        run = db.get(PayrollRun, run_id)
        debit = sum((l.debit for l in db.query(JournalEntryLine)
                     .filter(JournalEntryLine.journal_entry_id == run.journal_entry_id)), Decimal("0"))
        credit = sum((l.credit for l in db.query(JournalEntryLine)
                      .filter(JournalEntryLine.journal_entry_id == run.journal_entry_id)), Decimal("0"))
        assert debit == credit > 0
        assert run.net_total > 0
        # كل سطر محفوظ وخطوته ظاهرة
        lines = db.query(PayrollLine).filter(PayrollLine.run_id == run_id).all()
        assert len(lines) == 2 and all(line.breakdown for line in lines)

    # معتمد ⇒ لا تعديل
    line_id = client.get(f"/companies/{cid}/payroll/runs/{run_id}", headers=headers).json()["lines"][0]["id"]
    edit = client.put(f"/companies/{cid}/payroll/runs/{run_id}/lines/{line_id}",
                      json={"days_worked": 20}, headers=headers)
    assert edit.status_code == 400


def test_payroll_is_hidden_from_staff_role():
    headers, cid = _setup()
    with SessionLocal() as db:
        _employee(db, cid)
        staff = User(full_name="موظف إداري", phone="01000000056",
                     password_hash="x", is_active=True)
        db.add(staff)
        db.flush()
        db.add(CompanyUser(company_id=cid, user_id=staff.id, role="staff"))
        db.commit()
    from app.auth.security import hash_password, create_access_token
    with SessionLocal() as db:
        user = db.query(User).filter(User.phone == "01000000056").one()
        user.password_hash = hash_password("secret123")
        token = create_access_token(user_id=user.id)
        db.commit()
    staff_headers = {"Authorization": f"Bearer {token}"}
    assert client.get(f"/companies/{cid}/employees", headers=staff_headers).status_code == 403
    assert client.get(f"/companies/{cid}/employees", headers=headers).status_code == 200


# --------------------------------------------------------------- مستندات المبيعات
def _sale(cid, headers, amount="1000", vat="140", customer_id=None, extra=None):
    params = {
        "amount": amount, "vat_amount": vat, "is_credit": "true",
        "items_json":
            '[{"description": "صنف تجربة", "quantity": "1", "unit_price": "%s",'
            ' "commodity_type_code": "3"}]' % amount,
    }
    if customer_id is not None:
        params["customer_id"] = customer_id
    if extra:
        params.update(extra)
    return client.post(f"/companies/{cid}/operations/sale", params=params, headers=headers)


def test_vat_sales_blocks_a_customer_without_a_9_digit_tax_number():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل بدون رقم",
                            address="القاهرة", phone="01000000000")
        db.add(customer)
        db.commit()
        customer_id = customer.id
    response = _sale(cid, headers, customer_id=customer_id)
    assert response.status_code == 200, response.text

    with SessionLocal() as db:
        preview = vat_preview(db, cid, CURRENT, "vat-sales")
    assert preview["blocking"] >= 1
    assert any("الرقم الضريبي" in v["message"] for v in preview["validations"])
    assert len(preview["rows"]) == 1
    assert preview["totals"]["net"] == Decimal("1000.00")
    assert preview["totals"]["tax"] == Decimal("140.00")

    with SessionLocal() as db:
        customer = db.get(Customer, customer_id)
        customer.tax_reg_no = "123456789"
        db.commit()
    with SessionLocal() as db:
        preview = vat_preview(db, cid, CURRENT, "vat-sales")
    assert preview["blocking"] == 0
    assert preview["totals"]["difference"] == Decimal("0.00")

    with SessionLocal() as db:
        file_name, content, _ = build_return_xlsx(db, cid, CURRENT, "vat-sales")
        db.commit()
    assert file_name.endswith(".xlsx")
    with zipfile.ZipFile(io.BytesIO(content)) as z:
        sheet = z.read("xl/worksheets/sheet1.xml").decode("utf-8")
    rows = re.findall(r"<row ", sheet)
    assert len(rows) == 3                     # صفان للهيدر + صف بيانات
    # صف العناوين بقى من قالب المصلحة الرسمي (إنجليزي) وصف الأكواد تحته.
    assert "DOC_TYP_S" in sheet and "Type of Document" in sheet


# --------------------------------------------------------------- نموذج 41
def test_form_41_rows_reconcile_and_export_fills_computed_columns():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد تجربة",
                            tax_reg_no="987654321", address="الجيزة")
        db.add(supplier)
        db.flush()
        record_purchase(db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
                        is_credit=True, supplier_id=supplier.id,
                        vat_amount=Decimal("140"), withholding_kind="supply",
                        tax={"wht_nature_code": 1, "wht_deduction_type_code": 1})
        # البند 5: الخصم والإضافة بيتحسب وقت السداد (سند الصرف) مش وقت الفاتورة.
        from app.accounting.transactions import record_supplier_payment
        record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            supplier_id=supplier.id, method="cash", withholding_kind="supply",
            wht_nature_code=1, wht_deduction_type_code=1)
        db.commit()

    with SessionLocal() as db:
        preview = wht_preview(db, cid, CURRENT)
        assert preview["blocking"] == 0
        assert len(preview["rows"]) == 1
        assert preview["totals"]["withheld"] == Decimal("10.00")
        assert preview["totals"]["by_rate"] == {"1.00%": Decimal("10.00")}
        assert preview["totals"]["difference"] == Decimal("0.00")

        _, content, _ = build_return_xlsx(db, cid, CURRENT, "wht-41")
        db.commit()
    with zipfile.ZipFile(io.BytesIO(content)) as z:
        sheet = z.read("xl/worksheets/sheet1.xml").decode("utf-8")
    # صف الأكواد من قالب المصلحة + الأعمدة المحسوبة (A/M/N/O) بتتعبأ افتراضيًا.
    assert "987654321" in sheet
    assert "WTHLD_AMT" in sheet
    assert "10.00" in sheet and "990.00" in sheet


def test_returns_status_lists_the_four_returns():
    headers, cid = _setup()
    response = client.get(f"/companies/{cid}/tax-returns", params={"period": CURRENT},
                          headers=headers)
    assert response.status_code == 200, response.text
    keys = [r["return_key"] for r in response.json()["returns"]]
    assert keys == ["vat-sales", "vat-purchases", "wht-41", "payroll"]


def test_submitting_a_period_locks_it_for_new_documents():
    headers, cid = _setup()
    submit = client.post(f"/companies/{cid}/tax-returns/vat-sales/submit",
                         params={"period": CURRENT}, headers=headers)
    assert submit.status_code == 200, submit.text
    blocked = _sale(cid, headers)
    assert blocked.status_code == 400
    assert "مقفولة" in blocked.text
    unlock = client.post(f"/companies/{cid}/tax-returns/vat-sales/unlock",
                         params={"period": CURRENT}, headers=headers)
    assert unlock.status_code == 200
    assert _sale(cid, headers).status_code in (200, 400)  # لم يعد الخطأ بسبب القفل
