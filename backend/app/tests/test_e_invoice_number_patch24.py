"""البند 24-1 — رقمين على كل فاتورة بيع.

رقم البرنامج الداخلي (INV-000001) بيفضل يتولّد تلقائيًا ومايتعدلش، ورقم
الفاتورة الإلكترونية (internalId عند المصلحة) بيتسلسل من 1 مع أول فاتورة بيع،
ويقدر المستخدم يعدّله قبل الاعتماد، وفريد داخل الشركة، ومايتعارضش مع التسلسل
الداخلي. الـuuid بتاع المصلحة مالوش علاقة بالتسلسل ده ومالوش توليد تلقائي.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date

from fastapi.testclient import TestClient

from app.main import app
from app.models.base import Base, SessionLocal, engine
from app.models.tax import TaxPeriodLock

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")


def _setup(phone: str = "01000000099"):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={
        "full_name": "مالك الفواتير", "phone": phone,
        "email": f"{phone}@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": phone, "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة الفواتير"},
                      headers=headers).json()["id"]
    return headers, cid


def _sale(headers, cid, amount="100", e_number=None):
    params = {"amount": amount, "is_credit": "false", "method": "cash"}
    if e_number is not None:
        params["e_invoice_number"] = e_number
    response = client.post(f"/companies/{cid}/operations/sale",
                           params=params, headers=headers)
    assert response.status_code == 200, response.text
    return response.json()


def test_sequence_starts_at_one_and_increments_per_company():
    headers, cid = _setup()
    first = _sale(headers, cid, "100")
    second = _sale(headers, cid, "200")
    # الرقم الداخلي زي ما هو، والرقم الإلكتروني تسلسل مستقل.
    assert first["invoice_number"] == "INV-000001"
    assert first["e_invoice_number"] == "1"
    assert second["invoice_number"] == "INV-000002"
    assert second["e_invoice_number"] == "2"

    # شركة تانية لنفس المالك: التسلسل بيبدأ من 1 عندها لوحدها.
    other = client.post("/companies", params={"name": "شركة تانية"},
                        headers=headers).json()["id"]
    other_first = _sale(headers, other, "50")
    assert other_first["e_invoice_number"] == "1"


def test_typed_number_is_kept_and_sequence_continues_after_it():
    headers, cid = _setup()
    typed = _sale(headers, cid, "100", e_number="ETA-2026-0007")
    assert typed["e_invoice_number"] == "ETA-2026-0007"
    # اللي بعده بيكمل من أكبر رقم رقمي موجود (مفيش رقم رقمي ⇒ 1).
    following = _sale(headers, cid, "100")
    assert following["e_invoice_number"] == "1"


def test_edit_before_approval_and_it_shows_in_the_sales_list():
    headers, cid = _setup()
    sale = _sale(headers, cid, "100")
    response = client.patch(
        f"/companies/{cid}/operations/sales-invoices/{sale['invoice_id']}/e-invoice-number",
        params={"value": "ETA-2026-0009"}, headers=headers)
    assert response.status_code == 200, response.text
    assert response.json()["e_invoice_number"] == "ETA-2026-0009"

    report = client.get(f"/companies/{cid}/reports/sales", headers=headers).json()
    row = report["rows"][0]
    assert row["invoice_number"] == "INV-000001"          # الداخلي ما اتغيرش
    assert row["e_invoice_number"] == "ETA-2026-0009"     # بيظهر في قائمة المبيعات


def test_duplicate_is_refused_and_own_value_is_accepted():
    headers, cid = _setup()
    first = _sale(headers, cid, "100")
    second = _sale(headers, cid, "100")
    url = f"/companies/{cid}/operations/sales-invoices/{second['invoice_id']}/e-invoice-number"

    duplicate = client.patch(url, params={"value": first["e_invoice_number"]},
                             headers=headers)
    assert duplicate.status_code == 409, duplicate.text

    same = client.patch(url, params={"value": second["e_invoice_number"]},
                        headers=headers)
    assert same.status_code == 200, same.text


def test_internal_sequence_value_is_refused():
    headers, cid = _setup()
    sale = _sale(headers, cid, "100")
    response = client.patch(
        f"/companies/{cid}/operations/sales-invoices/{sale['invoice_id']}/e-invoice-number",
        params={"value": "INV-000001"}, headers=headers)
    assert response.status_code == 409, response.text


def test_edit_is_locked_after_the_period_is_submitted():
    headers, cid = _setup()
    sale = _sale(headers, cid, "100")
    with SessionLocal() as db:
        db.add(TaxPeriodLock(company_id=cid, return_key="vat-sales",
                             period=CURRENT, status="submitted"))
        db.commit()
    response = client.patch(
        f"/companies/{cid}/operations/sales-invoices/{sale['invoice_id']}/e-invoice-number",
        params={"value": "ETA-2026-0010"}, headers=headers)
    assert response.status_code == 400, response.text
    assert "مقفولة" in response.json()["detail"]
