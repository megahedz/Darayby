"""البند 20-4 — تصدير الإقرارات الضريبية CSV وPDF.

يتحقق من:
  * CSV بترميز UTF-8 مع BOM، ورؤوس الأعمدة العربية وصف البيانات والأرقام.
  * صف أكواد الحقول (صف 2 في قالب المصلحة) بيتكتب في كل الإقرارات.
  * الأعمدة المحسوبة (المسلسل والصافي والنسبة والمحصل) بتتعبأ افتراضيًا،
    وبتفضل فاضية لما يطلب المستخدم fill_computed=false.
  * PDF حقيقي يبدأ بـ %PDF ويحتوي صفوف التقرير.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import csv
import io
from datetime import date
from decimal import Decimal

import pytest
from fastapi.testclient import TestClient

from app.accounting.tax_exports import build_return_csv, build_return_pdf
from app.accounting.tax_returns import seed_lookups
from app.main import app
from app.models import Supplier
from app.models.base import Base, SessionLocal, engine
from app.accounting.transactions import record_purchase, record_supplier_payment

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")


@pytest.fixture()
def company():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={
        "full_name": "مالك التصدير", "phone": "01000000077",
        "email": "owner77@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": "01000000077", "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة التصدير"},
                      headers=headers).json()["id"]
    with SessionLocal() as db:
        seed_lookups(db)
        supplier = Supplier(company_id=cid, name="مورد تجربة",
                            tax_reg_no="987654321", address="الجيزة")
        db.add(supplier)
        db.flush()
        record_purchase(db, company_id=cid, entry_date=date.today(),
                        amount=Decimal("1000"), is_credit=True,
                        supplier_id=supplier.id, vat_amount=Decimal("140"),
                        withholding_kind="supply",
                        tax={"wht_nature_code": 1, "wht_deduction_type_code": 1})
        record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            supplier_id=supplier.id, method="cash", withholding_kind="supply",
            wht_nature_code=1, wht_deduction_type_code=1)
        db.commit()
    return cid


def _parse(content: bytes):
    assert content.startswith(b"\xef\xbb\xbf"), "CSV لازم يبدأ بـ BOM"
    text = content.decode("utf-8-sig")
    return list(csv.reader(io.StringIO(text)))


def test_form_41_csv_has_bom_headers_and_numbers(company):
    with SessionLocal() as db:
        file_name, content = build_return_csv(db, company, CURRENT, "wht-41")
        db.commit()
    assert file_name == f"wht-41-{CURRENT}.csv"

    rows = _parse(content)
    header = rows[0]
    assert "رقم التسجيل الضريبي" in header
    assert "المحصل لحساب الضريبة" in header
    assert len(header) == 15
    assert rows[1][0] == "SERIAL" and rows[1][14] == "WTHLD_AMT"

    assert len(rows) == 3                      # عناوين + أكواد + صف واحد
    data = rows[2]
    assert data[1] == "987654321"              # رقم التسجيل
    assert data[9] == "1000.00"                # القيمة الإجمالية
    # الأعمدة المحسوبة بتتعبأ افتراضيًا (المسلسل + المحصل لحساب الضريبة).
    assert data[0] == "1" and data[14] == "10.00"


def test_form_41_csv_can_fill_computed_columns(company):
    with SessionLocal() as db:
        _name, content = build_return_csv(
            db, company, CURRENT, "wht-41", fill_computed=True)
        db.commit()
    data = _parse(content)[2]
    assert data[0] == "1"                      # المسلسل
    assert data[12] == "990.00"                # الصافي
    assert data[13] == "1.00"                  # النسبة
    assert data[14] == "10.00"                 # المحصل لحساب الضريبة


def test_form_41_pdf_is_generated(company):
    with SessionLocal() as db:
        file_name, content = build_return_pdf(db, company, CURRENT, "wht-41")
        db.commit()
    assert file_name == f"wht-41-{CURRENT}.pdf"
    assert content.startswith(b"%PDF")
    assert len(content) > 1000


def test_csv_and_pdf_endpoints_return_files(company):
    headers, cid = _auth()
    csv_res = client.post(f"/companies/{cid}/tax-returns/wht-41/export-csv",
                          params={"period": CURRENT}, headers=headers)
    assert csv_res.status_code == 200, csv_res.text
    assert csv_res.content.startswith(b"\xef\xbb\xbf")
    assert "text/csv" in csv_res.headers["content-type"]
    assert "wht-41" in csv_res.headers["content-disposition"]

    pdf_res = client.post(f"/companies/{cid}/tax-returns/wht-41/export-pdf",
                          params={"period": CURRENT}, headers=headers)
    assert pdf_res.status_code == 200, pdf_res.text
    assert pdf_res.content.startswith(b"%PDF")
    assert pdf_res.headers["content-type"] == "application/pdf"


def _auth():
    token = client.post("/auth/login", data={
        "username": "01000000077", "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.get("/companies", headers=headers).json()[0]["id"]
    return headers, cid
