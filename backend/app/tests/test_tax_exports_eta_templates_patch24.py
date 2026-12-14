"""البند 24-2 — تصدير الإقرارات CSV على نماذج المصلحة الرسمية.

كل ملف CSV بيطلع بسطرين رأس: عناوين الأعمدة (صف 1) وأكواد الحقول (صف 2)،
مطابقين لقالب المصلحة الموجود في `backend/app/report_templates/` عمود بعمود،
والأعمدة المحسوبة بتتعبأ بدل ما تفضل فاضية.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import csv
import io
from datetime import date
from decimal import Decimal

import openpyxl
import pytest
from fastapi.testclient import TestClient

from app.accounting.tax_exports import TEMPLATE_DIR, TEMPLATE_FILES, build_return_csv
from app.accounting.tax_returns import seed_lookups
from app.accounting.transactions import record_purchase, record_sale, record_supplier_payment
from app.main import app
from app.models import Customer, Supplier
from app.models.base import Base, SessionLocal, engine

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")
RETURNS = ("vat-sales", "vat-purchases", "wht-41")


@pytest.fixture()
def company():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={
        "full_name": "مالك الإقرارات", "phone": "01000000123",
        "email": "owner123@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": "01000000123", "password": "secret123"}).json()["access_token"]
    cid = client.post("/companies", params={"name": "شركة الإقرارات"},
                      headers={"Authorization": f"Bearer {token}"}).json()["id"]
    with SessionLocal() as db:
        seed_lookups(db)
        customer = Customer(company_id=cid, name="عميل تجربة",
                            tax_reg_no="123456789", address="الإسكندرية")
        supplier = Supplier(company_id=cid, name="مورد تجربة",
                            tax_reg_no="987654321", address="الجيزة")
        db.add_all([customer, supplier])
        db.flush()
        record_sale(db, company_id=cid, entry_date=date.today(),
                    amount=Decimal("1000"), is_credit=True, customer_id=customer.id,
                    vat_amount=Decimal("140"),
                    items=[{"description": "صنف تجربة", "quantity": 1,
                            "unit_price": Decimal("1000"),
                            "commodity_type_code": "3"}])
        record_purchase(db, company_id=cid, entry_date=date.today(),
                        amount=Decimal("1000"), is_credit=True,
                        supplier_id=supplier.id, vat_amount=Decimal("140"),
                        goes_to_inventory=True,
                        withholding_kind="supply",
                        items=[{"description": "صنف تجربة", "quantity": 1,
                                "unit_price": Decimal("1000"),
                                "commodity_type_code": "3"}],
                        tax={"wht_nature_code": 1, "wht_deduction_type_code": 1})
        record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            supplier_id=supplier.id, method="cash", withholding_kind="supply",
            wht_nature_code=1, wht_deduction_type_code=1)
        db.commit()
    return cid


def _official_rows(return_key: str):
    """صف 1 وصف 2 من قالب المصلحة الرسمي كما هما في المستودع."""
    file_name, sheet_name = TEMPLATE_FILES[return_key]
    workbook = openpyxl.load_workbook(TEMPLATE_DIR / file_name, data_only=True)
    sheet = workbook[sheet_name] if sheet_name in workbook.sheetnames else workbook.worksheets[0]
    row1 = [("" if c is None else str(c)) for c in
            next(sheet.iter_rows(min_row=1, max_row=1, values_only=True))]
    row2 = [("" if c is None else str(c)) for c in
            next(sheet.iter_rows(min_row=2, max_row=2, values_only=True))]
    workbook.close()
    while row1 and row1[-1] == "":
        row1.pop()
    while row2 and row2[-1] == "":
        row2.pop()
    return row1, row2


def _csv_rows(company_id: int, return_key: str):
    with SessionLocal() as db:
        _name, content = build_return_csv(db, company_id, CURRENT, return_key)
        db.commit()
    assert content.startswith(b"\xef\xbb\xbf")
    return list(csv.reader(io.StringIO(content.decode("utf-8-sig"))))


@pytest.mark.parametrize("return_key", RETURNS)
def test_csv_header_and_code_row_match_the_official_template(company, return_key):
    rows = _csv_rows(company, return_key)
    row1, row2 = _official_rows(return_key)

    assert len(rows) >= 3, "لازم عناوين + أكواد + صف بيانات"
    assert rows[0] == row1, f"{return_key}: صف العناوين مش مطابق للقالب"
    assert rows[1] == row2, f"{return_key}: صف أكواد الحقول مش مطابق للقالب"
    # كل صف بيانات بنفس عدد أعمدة القالب.
    for data in rows[2:]:
        assert len(data) == len(row2)


@pytest.mark.parametrize("return_key", ("vat-sales", "vat-purchases"))
def test_vat_tax_block_is_filled(company, return_key):
    rows = _csv_rows(company, return_key)
    codes = rows[1]
    tax_index = codes.index("TAX_VAL")
    total_index = codes.index("TOTAL")
    net_index = codes.index("NET_AMM")
    data = rows[2]
    assert data[net_index] == "1000.00"
    assert data[tax_index] == "140.00"
    assert data[total_index] == "1140.00"


def test_form_41_computed_columns_are_filled(company):
    rows = _csv_rows(company, "wht-41")
    codes = rows[1]
    data = rows[2]
    assert data[codes.index("SERIAL")] == "1"
    assert data[codes.index("TRNS_NET_VAL")] == "990.00"
    assert data[codes.index("DED_PRCT")] == "1.00"
    assert data[codes.index("WTHLD_AMT")] == "10.00"
    # مكتب الضرائب مالوش مصدر في البرنامج — بيفضل فاضي (مذكور في الـPR).
    assert data[codes.index("TAX_OFF")] == ""
    assert data[codes.index("COD_OFF")] == ""
