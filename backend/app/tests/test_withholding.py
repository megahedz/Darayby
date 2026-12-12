"""ضريبة الخصم وفق قانون 91 لسنة 2005 (0.7.11).

تغطي: نِسَب الأنشطة (1% توريدات / 3% خدمات / 5% استشارات)، قيدَي البيع
والشراء المتوازنين مع حسابَي 1360/2160، حفظ النِسَب والمبالغ على الفاتورة،
الإعدادات (البطاقة الضريبية + تفعيل الضريبة)، ونقطة نهاية إشعار/شهادة الخصم
بصيغة PDF بخط عربي مضمّن.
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
from app.accounting.chart_of_accounts import seed_chart_of_accounts
from app.accounting.reports import general_ledger, trial_balance
from app.accounting.transactions import record_sale, record_purchase
from app.accounting.withholding import (
    WITHHOLDING_KINDS, amount_to_arabic_words, kind_rate, normalize_kind,
    withholding_for, WithholdingError,
)

client = TestClient(app)


def _setup_company():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مالك الضريبة",
                                          "phone": "01000000097",
                                          "email": "tax97@example.com",
                                          "password": "secret123"})
    token = client.post("/auth/login",
                        data={"username": "01000000097", "password": "secret123"}
                        ).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "محل الاختبار"}, headers=headers).json()["id"]
    return headers, cid


# ------------------------------------------------------------------ النِسَب
def test_kind_rates_are_1_3_5_percent():
    assert kind_rate("supply") == Decimal("1")
    assert kind_rate("service") == Decimal("3")
    assert kind_rate("consult") == Decimal("5")
    assert normalize_kind("توريدات") == "supply"
    assert normalize_kind("خدمات") == "service"
    assert normalize_kind("استشارات") == "consult"
    assert set(WITHHOLDING_KINDS) == {"supply", "service", "consult"}


def test_unknown_kind_and_bad_rate_are_rejected():
    with pytest.raises(WithholdingError):
        normalize_kind("مقاولات")
    with pytest.raises(WithholdingError):
        withholding_for(Decimal("100"), "supply", Decimal("150"))


def test_withholding_is_computed_on_the_amount_before_vat():
    amount, rate = withholding_for(Decimal("1000"), "service")
    assert amount == Decimal("30.00")
    assert rate == Decimal("3.00")
    # بلا نوع → بلا خصم (التفعيل اختياري لكل فاتورة)
    assert withholding_for(Decimal("1000"), None) == (Decimal("0.00"), Decimal("0.00"))


# --------------------------------------------------------- تحويل الحروف
@pytest.mark.parametrize("value,expected", [
    ("10", "عشرة جنيهات"),
    ("1000", "ألف جنيه"),
    ("15.50", "خمسة عشر جنيهًا وخمسون قرشًا"),
    ("0", "صفر جنيه"),
])
def test_amount_to_arabic_words(value, expected):
    assert amount_to_arabic_words(value).startswith(expected)


# ------------------------------------------------------------------ القيود
def _account_balance(db, cid, code):
    rep = general_ledger(db, cid, code)
    return rep["closing_balance"]


def test_sale_withholding_posts_at_collection_not_at_invoice():
    """البند 5: العميل بيخصم وقت التحصيل — الفاتورة وحدها بلا سطر WHT."""
    headers, cid = _setup_company()
    db = SessionLocal()
    customer = Customer(company_id=cid, name="عميل الخصم"); db.add(customer); db.flush()
    inv = record_sale(db, company_id=cid, entry_date=date.today(),
                      amount=Decimal("1000"), is_credit=True,
                      customer_id=customer.id, vat_amount=Decimal("140"),
                      withholding_kind="supply")
    db.commit()

    # الفاتورة بتحفظ النية/النسبة للقراءة والتقارير فقط.
    assert inv.withholding_amount == Decimal("10.00")      # 1%
    assert inv.withholding_rate == Decimal("1.00")
    assert inv.withholding_kind == "supply"
    assert inv.total == Decimal("1140.00")
    # لا 1360 وقت الفاتورة، والمدين من العميل بالإجمالي.
    assert _account_balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_RECEIVABLE.value) == Decimal("0.00")
    assert _account_balance(db, cid, SystemAccountCode.ACCOUNTS_RECEIVABLE.value) == Decimal("1140.00")
    assert trial_balance(db, cid)["is_balanced"]

    from app.accounting.transactions import record_customer_payment
    record_customer_payment(
        db, company_id=cid, entry_date=date.today(), amount=Decimal("1140"),
        customer_id=customer.id, method="cash", withholding_kind="supply",
        withholding_base=Decimal("1000"))
    db.commit()

    # التحصيل: 1360 = 10 (مدين)، 1100 = 1130 (مدين)، 1300 صفر.
    assert _account_balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_RECEIVABLE.value) == Decimal("10.00")
    assert _account_balance(db, cid, SystemAccountCode.CASH.value) == Decimal("1130.00")
    assert _account_balance(db, cid, SystemAccountCode.ACCOUNTS_RECEIVABLE.value) == Decimal("0.00")
    assert trial_balance(db, cid)["is_balanced"]


def test_purchase_withholding_posts_at_payment_not_at_invoice():
    """البند 5: إحنا بنخصم من المورد وقت السداد — الفاتورة وحدها بلا 2160."""
    headers, cid = _setup_company()
    db = SessionLocal()
    supplier = Supplier(company_id=cid, name="مورد الخصم", tax_reg_no="987654321")
    db.add(supplier); db.flush()
    inv = record_purchase(db, company_id=cid, entry_date=date.today(),
                          amount=Decimal("2000"), is_credit=True,
                          supplier_id=supplier.id, withholding_kind="consult")
    db.commit()

    assert inv.withholding_amount == Decimal("100.00")     # 5%
    assert inv.withholding_rate == Decimal("5.00")
    assert _account_balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_PAYABLE.value) == Decimal("0.00")
    assert _account_balance(db, cid, SystemAccountCode.ACCOUNTS_PAYABLE.value) == Decimal("2000.00")
    assert trial_balance(db, cid)["is_balanced"]

    from app.accounting.transactions import record_supplier_payment
    record_supplier_payment(
        db, company_id=cid, entry_date=date.today(), amount=Decimal("2000"),
        supplier_id=supplier.id, method="cash", withholding_kind="consult")
    db.commit()

    # السداد: 2100 صفر، 1100 = 1900 (دائن)، 2160 = 100 (دائن).
    assert _account_balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_PAYABLE.value) == Decimal("100.00")
    assert _account_balance(db, cid, SystemAccountCode.ACCOUNTS_PAYABLE.value) == Decimal("0.00")
    assert _account_balance(db, cid, SystemAccountCode.CASH.value) == Decimal("-1900.00")
    assert trial_balance(db, cid)["is_balanced"]


def test_invoice_without_kind_has_no_withholding():
    headers, cid = _setup_company()
    db = SessionLocal()
    inv = record_sale(db, company_id=cid, entry_date=date.today(),
                      amount=Decimal("500"), is_credit=False)
    db.commit()
    assert inv.withholding_amount == Decimal("0.00")
    assert inv.withholding_kind is None


def test_advance_regime_blocks_sales_withholding_but_not_purchases():
    """الدفعات المقدمة/نموذج 8 بيوقفوا الخصم على المبيعات فقط.

    سداد المورد بيفضل بيخصم عادي (2160 + صف نموذج 41).
    """
    headers, cid = _setup_company()
    client.post(f"/companies/{cid}/settings",
                params={"advance_payments_regime": "true"}, headers=headers)
    db = SessionLocal()
    customer = Customer(company_id=cid, name="عميل الدفعات"); db.add(customer)
    supplier = Supplier(company_id=cid, name="مورد الدفعات",
                        tax_reg_no="987654321")
    db.add(supplier); db.flush()

    from app.accounting.transactions import (
        record_customer_payment, record_supplier_payment,
    )
    from app.models.tax import WhtDeduction
    from app.accounting.engine import AccountingError

    with pytest.raises(AccountingError):
        record_customer_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
            customer_id=customer.id, method="cash", withholding_kind="service")
    db.rollback()

    record_supplier_payment(
        db, company_id=cid, entry_date=date.today(), amount=Decimal("2000"),
        supplier_id=supplier.id, method="cash", withholding_kind="consult")
    db.commit()

    assert _account_balance(db, cid, SystemAccountCode.WITHHOLDING_TAX_PAYABLE.value) == Decimal("100.00")
    assert _account_balance(db, cid, SystemAccountCode.CASH.value) == Decimal("-1900.00")
    assert db.query(WhtDeduction).filter(WhtDeduction.company_id == cid).count() == 1
    assert trial_balance(db, cid)["is_balanced"]
    db.close()


def test_supplier_exemption_blocks_purchase_withholding_only():
    """البند 15.4: استثناء المورد يوقف الخصم عنه فقط، لا على تحصيل العملاء."""
    headers, cid = _setup_company()
    db = SessionLocal()
    exempt = Supplier(company_id=cid, name="مورد دفعات",
                      tax_reg_no="987654321", applies_advance_payments=True)
    form8_supplier = Supplier(company_id=cid, name="مورد نموذج 8",
                              tax_reg_no="987654322", has_form8=True)
    normal = Supplier(company_id=cid, name="مورد عادي",
                      tax_reg_no="987654323")
    customer = Customer(company_id=cid, name="عميل عادي")
    db.add_all([exempt, form8_supplier, normal, customer])
    db.commit()
    exempt_id, form8_id, normal_id, customer_id = (
        exempt.id, form8_supplier.id, normal.id, customer.id)

    from app.accounting.transactions import (
        record_customer_payment, record_supplier_payment,
    )
    from app.accounting.engine import AccountingError

    for sid in (exempt_id, form8_id):
        with pytest.raises(AccountingError):
            record_supplier_payment(
                db, company_id=cid, entry_date=date.today(),
                amount=Decimal("1000"), supplier_id=sid, method="cash",
                withholding_kind="consult")
        db.rollback()

    # المورد العادي بيفضل بيخصم عادي.
    record_supplier_payment(
        db, company_id=cid, entry_date=date.today(), amount=Decimal("2000"),
        supplier_id=normal_id, method="cash", withholding_kind="consult")
    db.commit()
    assert _account_balance(
        db, cid, SystemAccountCode.WITHHOLDING_TAX_PAYABLE.value) == Decimal("100.00")

    # تحصيل العميل ما بيتأثرش باستثناءات المورد.
    record_customer_payment(
        db, company_id=cid, entry_date=date.today(), amount=Decimal("1000"),
        customer_id=customer_id, method="cash", withholding_kind="consult")
    db.commit()
    assert _account_balance(
        db, cid, SystemAccountCode.WITHHOLDING_TAX_RECEIVABLE.value) == Decimal("50.00")
    assert trial_balance(db, cid)["is_balanced"]
    db.close()


def test_supplier_exemption_flags_round_trip_over_the_api():
    headers, cid = _setup_company()
    created = client.post(
        f"/companies/{cid}/suppliers",
        params={"name": "مورد مستثنى", "applies_advance_payments": "true"},
        headers=headers)
    assert created.status_code == 200, created.text
    assert created.json()["applies_advance_payments"] is True
    rows = client.get(f"/companies/{cid}/suppliers", headers=headers).json()
    row = next(r for r in rows if r["name"] == "مورد مستثنى")
    assert row["applies_advance_payments"] is True
    assert row["has_form8"] is False


# ------------------------------------------------------- عبر الـ HTTP كاملًا
def test_settings_store_tax_card_and_toggle():
    headers, cid = _setup_company()
    res = client.post(f"/companies/{cid}/settings",
                      params={"tax_card_no": "234-567-891", "withholding_enabled": "true"},
                      headers=headers)
    assert res.status_code == 200, res.text
    data = res.json()
    assert data["tax_card_no"] == "234-567-891"
    assert data["withholding_enabled"] is True


def test_sale_endpoint_accepts_withholding_and_notice_downloads():
    headers, cid = _setup_company()
    client.post(f"/companies/{cid}/settings", params={"tax_card_no": "111-222-333"},
                headers=headers)
    res = client.post(f"/companies/{cid}/operations/sale",
                      params={"amount": "1000", "is_credit": "false",
                              "withholding_kind": "service"},
                      headers=headers)
    assert res.status_code == 200, res.text
    invoice_id = res.json()["invoice_id"]

    db = SessionLocal()
    from app.models.documents import SalesInvoice
    inv = db.query(SalesInvoice).filter(SalesInvoice.id == invoice_id).one()
    assert inv.withholding_amount == Decimal("30.00")     # 3% خدمات

    notice = client.get(f"/companies/{cid}/withholding-notice/sale/{invoice_id}",
                        headers=headers)
    assert notice.status_code == 200, notice.text
    assert notice.headers["content-type"].startswith("application/pdf")
    assert notice.content.startswith(b"%PDF-1.")
    # خط عربي مضمّن + شعار الشركة داخل الورقة
    assert b"/FontFile2" in notice.content
    assert b"/DCTDecode" in notice.content
    assert "filename*=UTF-8''" in notice.headers["content-disposition"]


def test_notice_rejected_when_invoice_has_no_withholding():
    headers, cid = _setup_company()
    res = client.post(f"/companies/{cid}/operations/sale",
                      params={"amount": "100", "is_credit": "false"}, headers=headers)
    invoice_id = res.json()["invoice_id"]
    notice = client.get(f"/companies/{cid}/withholding-notice/sale/{invoice_id}",
                        headers=headers)
    assert notice.status_code == 400

    # نوع مستند مجهول → 404
    bad = client.get(f"/companies/{cid}/withholding-notice/zzz/{invoice_id}",
                     headers=headers)
    assert bad.status_code == 404


def test_backup_carries_withholding_fields():
    headers, cid = _setup_company()
    client.post(f"/companies/{cid}/settings",
                params={"tax_card_no": "999", "withholding_enabled": "true"},
                headers=headers)
    res = client.post(f"/companies/{cid}/operations/purchase",
                      params={"amount": "1000", "is_credit": "false",
                              "withholding_kind": "supply"}, headers=headers)
    assert res.status_code == 200, res.text

    backup = client.get(f"/companies/{cid}/backup", headers=headers).json()
    assert backup["company"]["tax_card_no"] == "999"
    assert backup["company"]["withholding_enabled"] is True
    assert backup["purchase_invoices"][0]["withholding_kind"] == "supply"
    assert backup["purchase_invoices"][0]["withholding_amount"] == "10.00"

    # الاستعادة تحفظها كما هي
    restored = client.post(f"/companies/{cid}/restore", json=backup, headers=headers)
    assert restored.status_code == 200, restored.text
    backup2 = client.get(f"/companies/{cid}/backup", headers=headers).json()
    assert backup2["purchase_invoices"][0]["withholding_amount"] == "10.00"
    assert backup2["company"]["withholding_enabled"] is True
