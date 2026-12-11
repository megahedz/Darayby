"""البند 1 (تطبيق ض.ق.م على الشراء)، البند 2 (إلغاء الفاتورة)، البند 4
(ض.ق.م ربع سنوي + إعدادات 2025)، والبند 5 (استثناءات الخصم والإضافة).

كل الاختبارات بتمر من الـ HTTP بنفس اللي التطبيق بيعمله، وبتتحقق من القيد
والدفاتر والإقرارات — عشان القاعدة الحاكمة: المصدر الوحيد للحقيقة هو القيد.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date, timedelta
from decimal import Decimal

from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.main import app
from app.models import Customer, Product, Supplier
from app.models.accounts import SystemAccountCode
from app.models.documents import DocumentStatus, PurchaseInvoice, SalesInvoice
from app.models.inventory import StockMovement
from app.models.tax import WhtDeduction
from app.models.journal import JournalEntry
from app.models.misc import AuditLog
from app.accounting.tax_returns import (
    ensure_not_locked, is_locked, quarter_of_month, vat_preview, wht_preview,
)
from app.accounting.reports import general_ledger, trial_balance
from app.accounting.transactions import (
    record_purchase, record_sale, record_supplier_payment,
)

client = TestClient(app)

PHONE = "01000000031"


def _setup():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={
        "full_name": "مالك التصحيح", "phone": PHONE,
        "email": "patch31@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": PHONE, "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة التصحيح"},
                       headers=headers).json()["id"]
    return headers, cid


def _balance(db, cid, code):
    return general_ledger(db, cid, code)["closing_balance"]


def _product(db, cid, name, stock=10, cost="100"):
    p = Product(company_id=cid, name=name, unit="قطعة",
                purchase_price=Decimal(cost), selling_price=Decimal("150"),
                current_stock=Decimal(stock), minimum_stock=Decimal("0"))
    db.add(p)
    db.flush()
    return p


# ===================================================== 1) تطبيق ض.ق.م؟
def test_purchase_vat_off_has_no_vat_line_and_is_out_of_the_return():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد الشراء", tax_reg_no="123456789")
        db.add(supplier)
        db.commit()
        supplier_id = supplier.id

    response = client.post(
        f"/companies/{cid}/operations/purchase",
        params={"amount": "1000", "supplier_id": supplier_id,
                "vat_amount": "140", "apply_vat": "false"},
        headers=headers)
    assert response.status_code == 200, response.text

    with SessionLocal() as db:
        inv = db.query(PurchaseInvoice).one()
        assert inv.vat_applied is False
        assert inv.vat_amount == Decimal("0.00")
        assert _balance(db, cid, SystemAccountCode.INPUT_VAT_RECEIVABLE.value) == Decimal("0.00")
        preview = vat_preview(db, cid, date.today().strftime("%Y-%m"), "vat-purchases")
    assert all("مورد الشراء" not in str(row[4]) for row in preview["rows"])

    # والفترة نفسها بـ «تطبيق الضريبة» (الافتراضي) بتظهر في الإقرار.
    with SessionLocal() as db:
        _product(db, cid, "صنف الشراء", stock=0)
        db.commit()
        product_id = db.query(Product.id).order_by(Product.id.desc()).first()[0]
    response = client.post(
        f"/companies/{cid}/operations/purchase",
        params={"amount": "500", "supplier_id": supplier_id, "method": "cash",
                "vat_amount": "70", "items_json": (
                    f'[{{"product_id": {product_id}, "quantity": 5, '
                    f'"unit_price": 100, "commodity_type_code": "3"}}]')},
        headers=headers)
    assert response.status_code == 200, response.text
    with SessionLocal() as db:
        preview = vat_preview(db, cid, date.today().strftime("%Y-%m"), "vat-purchases")
        assert len(preview["rows"]) == 1
        assert _balance(db, cid, SystemAccountCode.INPUT_VAT_RECEIVABLE.value) == Decimal("70.00")


# ===================================================== 2) إلغاء الفاتورة
def test_cancel_sales_invoice_creates_a_credit_note_and_reverses_everything():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل الإلغاء", tax_reg_no="123456789",
                            address="القاهرة")
        db.add(customer)
        product = _product(db, cid, "صنف الإلغاء", stock=10, cost="100")
        db.commit()
        customer_id, product_id = customer.id, product.id

    response = client.post(
        f"/companies/{cid}/operations/sale",
        params={"amount": "1000", "is_credit": "true", "customer_id": customer_id,
                "vat_amount": "140", "items_json": (
                    f'[{{"product_id": {product_id}, "quantity": 10, '
                    f'"unit_price": 100, "commodity_type_code": "3"}}]')},
        headers=headers)
    assert response.status_code == 200, response.text
    invoice_id = response.json()["invoice_id"]

    with SessionLocal() as db:
        before = trial_balance(db, cid)
    response = client.post(
        f"/companies/{cid}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "فاتورة مكررة"}, headers=headers)
    assert response.status_code == 200, response.text
    result = response.json()
    assert result["notice_number"].startswith("CN-")
    assert result["notice_id"] != invoice_id

    with SessionLocal() as db:
        original = db.get(SalesInvoice, invoice_id)
        notice = db.get(SalesInvoice, result["notice_id"])
        assert original.status == DocumentStatus.VOIDED
        assert original.cancel_reason == "فاتورة مكررة"
        assert notice.reverses_document_id == invoice_id
        assert notice.invoice_number == original.invoice_number.replace("INV-", "CN-")
        # عكس القيد: كل سطر بقى معكوس — صافي التأثير صفر.
        assert _balance(db, cid, SystemAccountCode.ACCOUNTS_RECEIVABLE.value) == Decimal("0.00")
        assert _balance(db, cid, SystemAccountCode.SALES_REVENUE.value) == Decimal("0.00")
        assert _balance(db, cid, SystemAccountCode.OUTPUT_VAT_PAYABLE.value) == Decimal("0.00")
        # عكس المخزون: الكمية رجعت.
        assert db.get(Product, product_id).current_stock == Decimal("10.000")
        assert trial_balance(db, cid)["is_balanced"]
        after = trial_balance(db, cid)
        assert after["total_debit"] - after["total_credit"] == (
            before["total_debit"] - before["total_credit"])

        # الإشعار بيظهر في تصدير ض.ق.م بمبلغ سالب وفترة الإشعار.
        preview = vat_preview(db, cid, date.today().strftime("%Y-%m"), "vat-sales")
        assert any(row[0] == 3 for row in preview["rows"])
        assert preview["totals"]["net"] == Decimal("0.00")

        assert db.query(AuditLog).filter(
            AuditLog.action == "cancel_invoice",
            AuditLog.entity_id == invoice_id).count() == 1

    # ممنوع الإلغاء مرتين، وممنوع إلغاء الإشعار نفسه.
    again = client.post(
        f"/companies/{cid}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "تكرار"}, headers=headers)
    assert again.status_code == 400
    assert "ملغاة" in again.json()["detail"]
    notice_cancel = client.post(
        f"/companies/{cid}/operations/sales-invoices/{result['notice_id']}/cancel",
        json={"reason": "تكرار"}, headers=headers)
    assert notice_cancel.status_code == 400


def test_cancel_refuses_a_locked_period_and_a_reason_is_required():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل مقفول", tax_reg_no="123456789",
                            address="القاهرة")
        db.add(customer)
        db.commit()
        customer_id = customer.id
    sale = client.post(
        f"/companies/{cid}/operations/sale",
        params={"amount": "100", "is_credit": "true", "customer_id": customer_id},
        headers=headers).json()
    invoice_id = sale["invoice_id"]

    no_reason = client.post(
        f"/companies/{cid}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "  "}, headers=headers)
    assert no_reason.status_code == 400
    assert "سبب الإلغاء" in no_reason.json()["detail"]

    period = date.today().strftime("%Y-%m")
    lock = client.post(f"/companies/{cid}/tax-returns/vat-sales/submit",
                        params={"period": period}, headers=headers)
    assert lock.status_code == 200, lock.text
    locked = client.post(
        f"/companies/{cid}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "بعد التقديم"}, headers=headers)
    assert locked.status_code == 400
    assert "مقفولة" in locked.json()["detail"]


def test_cancel_refuses_an_invoice_that_already_has_a_receipt():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل السند", tax_reg_no="123456789",
                            address="القاهرة")
        db.add(customer)
        db.commit()
        customer_id = customer.id
    sale = client.post(
        f"/companies/{cid}/operations/sale",
        params={"amount": "100", "is_credit": "true", "customer_id": customer_id},
        headers=headers).json()
    invoice_id = sale["invoice_id"]

    from app.accounting.transactions import record_customer_payment
    with SessionLocal() as db:
        record_customer_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("100"),
            customer_id=customer_id, method="cash", invoice_id=invoice_id)
        db.commit()

    refused = client.post(
        f"/companies/{cid}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "بعد التحصيل"}, headers=headers)
    assert refused.status_code == 400
    assert "سند قبض" in refused.json()["detail"]


def test_cancel_purchase_invoice_reverses_stock_and_vat():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد الإلغاء", tax_reg_no="123456789")
        db.add(supplier)
        product = _product(db, cid, "صنف شراء", stock=0)
        db.commit()
        supplier_id, product_id = supplier.id, product.id

    purchase = client.post(
        f"/companies/{cid}/operations/purchase",
        params={"amount": "1000", "supplier_id": supplier_id, "vat_amount": "140",
                "items_json": (
                    f'[{{"product_id": {product_id}, "quantity": 10, '
                    f'"unit_price": 100, "commodity_type_code": "3"}}]')},
        headers=headers)
    assert purchase.status_code == 200, purchase.text
    invoice_id = purchase.json()["invoice_id"]

    with SessionLocal() as db:
        assert db.get(Product, product_id).current_stock == Decimal("10.000")

    canceled = client.post(
        f"/companies/{cid}/operations/purchase-invoices/{invoice_id}/cancel",
        json={"reason": "فاتورة مورد خاطئة"}, headers=headers)
    assert canceled.status_code == 200, canceled.text
    assert canceled.json()["notice_number"].startswith("DN-")

    with SessionLocal() as db:
        assert db.get(Product, product_id).current_stock == Decimal("0.000")
        assert db.get(PurchaseInvoice, invoice_id).status == DocumentStatus.VOIDED
        assert _balance(db, cid, SystemAccountCode.INPUT_VAT_RECEIVABLE.value) == Decimal("0.00")
        assert _balance(db, cid, SystemAccountCode.INVENTORY.value) == Decimal("0.00")
        assert trial_balance(db, cid)["is_balanced"]


# ===================================================== 4) ربع سنوي
def test_quarter_bounds_and_lock_cover_three_months():
    headers, cid = _setup()
    response = client.post(
        f"/companies/{cid}/settings",
        params={"vat_filing_frequency": "quarterly"}, headers=headers)
    assert response.status_code == 200
    assert response.json()["vat_filing_frequency"] == "quarterly"

    assert quarter_of_month("2026-01") == "2026-Q1"
    assert quarter_of_month("2026-12") == "2026-Q4"

    with SessionLocal() as db:
        # 2026-05 ينتمي للربع 2026-Q2 — القفل بالربع يمنع أي شهر فيه.
        assert not is_locked(db, cid, "vat-sales", "2026-Q2")
    locked = client.post(f"/companies/{cid}/tax-returns/vat-sales/submit",
                          params={"period": "2026-Q2"}, headers=headers)
    assert locked.status_code == 200, locked.text
    with SessionLocal() as db:
        assert is_locked(db, cid, "vat-sales", "2026-Q2")
        # أي فاتورة في مايو (الربع) مقفولة، وأبريل/يونيو كمان.
        for month in ("2026-04", "2026-05", "2026-06"):
            try:
                ensure_not_locked(db, cid, month)
            except Exception as e:
                assert "مقفولة" in str(e)
            else:
                raise AssertionError(f"{month} should be locked by the quarter")


    # تغيير الدورية وفيه فترة مقفولة → مرفوض.
    denied = client.post(
        f"/companies/{cid}/settings",
        params={"vat_filing_frequency": "monthly"}, headers=headers)
    assert denied.status_code == 400
    assert "مقفولة" in denied.json()["detail"]


def test_vat_preview_uses_the_quarter_range():
    headers, cid = _setup()
    with SessionLocal() as db:
        customer = Customer(company_id=cid, name="عميل الربع", tax_reg_no="123456789",
                            address="القاهرة")
        db.add(customer)
        product = _product(db, cid, "صنف الربع", stock=10)
        db.commit()
        customer_id, product_id = customer.id, product.id
    inv = client.post(
        f"/companies/{cid}/operations/sale",
        params={"amount": "1000", "is_credit": "true", "customer_id": customer_id,
                "vat_amount": "140", "items_json": (
                    f'[{{"product_id": {product_id}, "quantity": 10, '
                    f'"unit_price": 100, "commodity_type_code": "3"}}]')},
        headers=headers).json()

    with SessionLocal() as db:
        period = date.today().strftime("%Y-%m")
        quarter = f"{date.today().year}-Q{(date.today().month - 1) // 3 + 1}"
        monthly = vat_preview(db, cid, period, "vat-sales")
        quarterly = vat_preview(db, cid, quarter, "vat-sales")
    assert len(monthly["rows"]) == 1
    assert quarterly["totals"]["net"] == monthly["totals"]["net"]
    assert quarterly["label"] == monthly["label"]


# ============================================== 5) استثناءات الخصم والإضافة
def test_both_exceptions_disable_withholding_on_sales_only():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد النظام", tax_reg_no="987654321")
        db.add(supplier)
        customer = Customer(company_id=cid, name="عميل النظام", tax_reg_no="123456789")
        db.add(customer)
        db.commit()
        supplier_id, customer_id = supplier.id, customer.id

    for params in ({"advance_payments_regime": "true"},
                    {"income_tax_amendments_2025": "true",
                     "facilitation_form8_obtained": "true"}):
        reset = client.post(f"/companies/{cid}/settings", params={
            "advance_payments_regime": "false",
            "income_tax_amendments_2025": "false",
            "facilitation_form8_obtained": "false"}, headers=headers)
        assert reset.status_code == 200
        turned_on = client.post(f"/companies/{cid}/settings", params=params,
                                 headers=headers)
        assert turned_on.status_code == 200
        settings = turned_on.json()
        # المبيعات بس هي الموقوفة؛ المشتريات شغالة عادي.
        assert settings["withholding_allowed"] is False
        assert settings["withholding_allowed_sales"] is False
        assert settings["withholding_allowed_purchases"] is True
        assert settings["withholding_blocked_reason"]

        purchase = client.post(
            f"/companies/{cid}/operations/supplier-payment",
            params={"amount": "1000", "supplier_id": supplier_id,
                    "withholding_kind": "service"}, headers=headers)
        assert purchase.status_code == 200, purchase.text

        sale = client.post(
            f"/companies/{cid}/operations/customer-payment",
            params={"amount": "1000", "customer_id": customer_id,
                    "withholding_kind": "service"}, headers=headers)
        assert sale.status_code == 400
        assert "موقوف" in sale.json()["detail"]

    # إطفاء الاستثناءات يرجع الخصم شغال.
    reset = client.post(f"/companies/{cid}/settings", params={
        "advance_payments_regime": "false",
        "income_tax_amendments_2025": "false",
        "facilitation_form8_obtained": "false"}, headers=headers)
    assert reset.json()["withholding_allowed"] is True


def test_form_41_rows_come_from_the_payment_and_reconcile_with_2160():
    headers, cid = _setup()
    with SessionLocal() as db:
        supplier = Supplier(company_id=cid, name="مورد نموذج 41",
                            tax_reg_no="987654321", address="الجيزة")
        db.add(supplier)
        db.flush()
        record_purchase(db, company_id=cid, entry_date=date.today(),
                        amount=Decimal("1000"), is_credit=True,
                        supplier_id=supplier.id, vat_amount=Decimal("140"),
                        withholding_kind="service")
        # الفاتورة وحدها بلا صف نموذج 41.
        assert db.query(WhtDeduction).count() == 0
        record_supplier_payment(
            db, company_id=cid, entry_date=date.today(), amount=Decimal("1140"),
            supplier_id=supplier.id, method="cash", withholding_kind="service",
            withholding_base=Decimal("1000"),
            wht_nature_code=1, wht_deduction_type_code=1)
        db.commit()
        row = db.query(WhtDeduction).one()
        assert row.source_kind == "payment"
        assert row.withheld_amount == Decimal("30.00")
        assert row.gross_amount == Decimal("1000.00")

        preview = wht_preview(db, cid, date.today().strftime("%Y-%m"))
        assert preview["totals"]["withheld"] == Decimal("30.00")
        assert preview["totals"]["difference"] == Decimal("0.00")
        assert preview["blocking"] == 0


def test_withholding_rates_are_per_company_and_editable():
    headers, cid = _setup()
    lookups = client.get(f"/companies/{cid}/tax-lookups", headers=headers)
    assert lookups.status_code == 200, lookups.text
    rates = {r["kind"]: Decimal(r["rate_pct"]) for r in lookups.json()["wht_rates"]}
    assert rates == {"supply": Decimal("1.00"), "service": Decimal("3.00"),
                      "consult": Decimal("5.00")}
    assert lookups.json()["withholding_allowed"] is True
