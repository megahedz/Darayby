"""
«إلغاء الفاتورة» (البند 2 في مواصفة المالك).

القاعدة الحاكمة: فاتورة مُرحَّلة **لا تُعدَّل ولا تُحذف أبدًا**. الإلغاء بينشئ
مستندًا جديدًا وقيدًا عكسيًا، وبيعلّم الأصل «ملغاة»:

  1. إشعار دائن (فاتورة بيع) / إشعار مدين (فاتورة شراء) مربوط بالأصل عبر
     `reverses_document_id`، برقم من خدمة الترقيم، بنفس البنود والكميات
     والمبالغ، ونوع المستند الضريبي من نماذج المصلحة (٣ = إشعار خصم في
     نموذجَي المبيعات والمشتريات — راجع مع المحاسب).
  2. قيد عكسي (تبديل المدين والدائن في كل سطر الأصل، بما فيه ض.ق.م وأي
     سطر خصم وإضافة) مربوط بالقيد الأصلي.
  3. عكس المخزون لو الفاتورة حرّكت رصيدًا (نرجّع الكمية والتكلفة؛ ولو
     الصنف اتباع كله وحيصير الرصيد سالبًا بنمنع برسالة عربية واضحة).
  4. الأصل يتعلّم «ملغاة» ومينفعش يتلغي مرتين.

الموانع (رسالة عربية لكل واحدة): فيه سندات قبض/دفع مربوطة بالفاتورة (لازم
نعكس السند الأول)، الفترة مقفولة بعد التقديم (نصدر الإشعار بتاريخ فترة
مفتوحة)، أو المستخدم مش مالك/محاسب.
"""
from __future__ import annotations

from datetime import date
from decimal import Decimal
from typing import Optional

from sqlalchemy.orm import Session

from app.models.documents import (
    DocumentStatus, Payment, PurchaseInvoice, PurchaseInvoiceItem,
    SalesInvoice, SalesInvoiceItem,
)
from app.models.company import Company
from app.models.inventory import Product
from app.models.journal import JournalEntry
from app.accounting.engine import AccountingService, AccountingError, money
from app.accounting.inventory import consume_stock, return_stock
from app.accounting.numbering import (
    next_credit_note_number, next_debit_note_number,
)
from app.accounting.tax_returns import is_locked, vat_filing_period

# نوع المستند الضريبي للإشعار في نموذجَي المصلحة (٢ إشعار إضافة / ٣ إشعار خصم).
# الإشعار الدائن للبيع والإشعار المدين للشراء بيترحّلوا كلاهما كنوع «٣ إشعار
# خصم» في ملف المصلحة — راجع المحاسب لو النموذج الرسمي حدد غير كده.
NOTICE_DOC_TYPE = 3


class CancellationError(AccountingError):
    """رفض إلغاء فاتورة — الرسالة عربية للمستخدم."""


def _entry_applied(db: Session, company_id: int, invoice_id: int) -> bool:
    """فيه سند قبض/دفع متسجّل على الفاتورة دي؟ (ممنوع الإلغاء قبله)."""
    row = (
        db.query(Payment.id)
        .filter(Payment.company_id == company_id,
                Payment.applied_invoice_id == invoice_id)
        .first()
    )
    return row is not None


def _product(db: Session, company_id: int, product_id: Optional[int]) -> Optional[Product]:
    if product_id is None:
        return None
    return (
        db.query(Product)
        .filter(Product.id == product_id, Product.company_id == company_id)
        .one_or_none()
    )


def _catalog_mode(db: Session, company_id: int) -> bool:
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    return bool(company and company.catalog_mode)


def _check_period_open(db: Session, company_id: int, kind: str) -> str:
    """الإشعار بيتأرّخ بنهاره — لازم فترة مفتوحة (مش مقفولة بعد التقديم)."""
    today = date.today()
    month = today.strftime("%Y-%m")
    vat_key = "vat-sales" if kind == "sale" else "vat-purchases"
    period = vat_filing_period(db, company_id, month)
    if is_locked(db, company_id, vat_key, period):
        raise CancellationError(
            f"الفترة {period} مقفولة بعد التقديم ({vat_key}) — أصدر الإشعار "
            "بتاريخ فترة مفتوحة، مش بتعديل الفاتورة الأصلية."
        )
    return month


def _shift_stock(db: Session, company_id: int, kind: str, invoice,
                   items: list, entry_date: date) -> None:
    """نعكس حركة المخزون لو الفاتورة الأصلية حرّكت رصيدًا.

    بيع → نرجّع الكمية بتكلفتها الأصلية (سطر البند)، شراء → نشيل الكمية
    اللي استلمناها؛ ولو الرصيد مش كفاية بنمنع برسالة عربية واضحة.
    """
    if _catalog_mode(db, company_id):
        return  # «وضع الأصناف»: مفيش جرد أصلًا، فمفيش حركة تُعكس
    for item in items:
        if item.product_id is None:
            continue
        product = _product(db, company_id, item.product_id)
        if product is None:
            continue
        quantity = Decimal(item.quantity or 0)
        if quantity <= 0:
            continue
        unit = money(Decimal(item.line_total or 0) / quantity)
        if kind == "sale":
            return_stock(
                db, company_id=company_id, entry_date=entry_date, product=product,
                quantity=quantity, unit_cost=unit,
                reference_type="sale_cancel", reference_id=invoice.id,
            )
        else:
            try:
                consume_stock(
                    db, company_id=company_id, entry_date=entry_date, product=product,
                    quantity=quantity,
                    reference_type="purchase_cancel", reference_id=invoice.id,
                )
            except AccountingError as e:
                raise CancellationError(
                    f"ما نفعش نلغي الفاتورة: «{product.name}» اتباع كله والرصيد "
                    f"مش كفاية للعكس ({e})."
                )


def cancel_invoice(
    db: Session, *, company_id: int, kind: str, invoice_id: int,
    reason: str, user_id: Optional[int] = None,
) -> dict:
    """ينفّذ الإلغاء كامل داخل ترانزاكشن واحدة ويرجّع أرقام المستند الجديد.

    kind = "sale" | "purchase". القيد العكسي مربوط بالقيد الأصلي، والأصل
    بيتعلّم VOIDED بسبب الإلغاء — ممنوع الإلغاء مرتين.
    """
    if kind not in ("sale", "purchase"):
        raise CancellationError("نوع الفاتورة غير معروف.")
    reason = (reason or "").strip()
    if not reason:
        raise CancellationError("سبب الإلغاء مطلوب — اكتب سببًا واضحًا في الإشعار.")
    period = _check_period_open(db, company_id, kind)

    if kind == "sale":
        invoice = (
            db.query(SalesInvoice)
            .filter(SalesInvoice.id == invoice_id,
                    SalesInvoice.company_id == company_id)
            .one_or_none()
        )
        item_model, item_fk = SalesInvoiceItem, "sales_invoice_id"
    else:
        invoice = (
            db.query(PurchaseInvoice)
            .filter(PurchaseInvoice.id == invoice_id,
                    PurchaseInvoice.company_id == company_id)
            .one_or_none()
        )
        item_model, item_fk = PurchaseInvoiceItem, "purchase_invoice_id"
    if invoice is None:
        raise CancellationError("الفاتورة غير موجودة في هذه الشركة.")
    if invoice.status == DocumentStatus.VOIDED:
        raise CancellationError("الفاتورة ملغاة بالفعل — مينفعش تتلغي مرتين.")
    if getattr(invoice, "reverses_document_id", None):
        raise CancellationError("ده إشعار — مينفعش يتلغي هو كمان.")
    if _entry_applied(db, company_id, invoice.id):
        raise CancellationError(
            "الفاتورة عليها سند قبض/دفع — اعكس السند الأول وبعدها الغِ الفاتورة."
        )
    existing = (
        db.query(type(invoice).id)
        .filter(type(invoice).company_id == company_id,
                type(invoice).reverses_document_id == invoice.id)
        .first()
    )
    if existing is not None:
        raise CancellationError("فيه إشعار بإلغاء الفاتورة دي بالفعل.")

    items = (
        db.query(item_model)
        .filter(getattr(item_model, item_fk) == invoice.id)
        .order_by(item_model.id)
        .all()
    )
    today = date.today()

    _shift_stock(db, company_id, kind, invoice, items, today)

    # القيد العكسي — من القيد الأصلي نفسه (مش إعادة حساب الأرقام).
    entry_id = None
    if invoice.journal_entry_id:
        original = (
            db.query(JournalEntry)
            .filter(JournalEntry.id == invoice.journal_entry_id,
                    JournalEntry.company_id == company_id)
            .one_or_none()
        )
        if original is not None:
            entry = AccountingService.reverse_journal_entry(
                db, company_id=company_id, original_entry=original, entry_date=today,
                description=f"عكس إلغاء {invoice.invoice_number} — {reason}",
            )
            entry.is_reversal_of = original.id
            entry_id = entry.id

    if kind == "sale":
        notice = SalesInvoice(
            company_id=company_id,
            invoice_number=next_credit_note_number(db, company_id),
            invoice_date=today,
            customer_id=invoice.customer_id,
            payment_method=invoice.payment_method,
            is_credit=invoice.is_credit,
            subtotal=invoice.subtotal,
            vat_amount=invoice.vat_amount,
            total=invoice.total,
            status=DocumentStatus.CONFIRMED,
            withholding_kind=invoice.withholding_kind,
            withholding_rate=invoice.withholding_rate,
            withholding_amount=invoice.withholding_amount,
            tax_doc_type=NOTICE_DOC_TYPE,
            tax_type=invoice.tax_type,
            schedule_type=invoice.schedule_type,
            statement_type=invoice.statement_type,
            reference=invoice.reference,
            reverses_document_id=invoice.id,
            cancel_reason=reason,
        )
        db.add(notice)
        db.flush()
        for item in items:
            db.add(SalesInvoiceItem(
                sales_invoice_id=notice.id, product_id=item.product_id,
                description=item.description, quantity=item.quantity,
                unit_price=item.unit_price, discount=item.discount,
                line_total=item.line_total, product_code=item.product_code,
                unit_of_measure=item.unit_of_measure, tax_rate=item.tax_rate,
                commodity_type_code=item.commodity_type_code,
                statement_type=item.statement_type,
            ))
    else:
        notice = PurchaseInvoice(
            company_id=company_id,
            invoice_number=next_debit_note_number(db, company_id),
            invoice_date=today,
            supplier_id=invoice.supplier_id,
            payment_method=invoice.payment_method,
            is_credit=invoice.is_credit,
            subtotal=invoice.subtotal,
            vat_amount=invoice.vat_amount,
            total=invoice.total,
            status=DocumentStatus.CONFIRMED,
            withholding_kind=invoice.withholding_kind,
            withholding_rate=invoice.withholding_rate,
            withholding_amount=invoice.withholding_amount,
            supplier_invoice_no=invoice.supplier_invoice_no,
            tax_doc_type=NOTICE_DOC_TYPE,
            tax_type=invoice.tax_type,
            schedule_type=invoice.schedule_type,
            statement_type=invoice.statement_type,
            destination=invoice.destination,
            wht_nature_code=invoice.wht_nature_code,
            wht_deduction_type_code=invoice.wht_deduction_type_code,
            reference=invoice.reference,
            reverses_document_id=invoice.id,
            cancel_reason=reason,
            vat_applied=invoice.vat_applied,
        )
        db.add(notice)
        db.flush()
        for item in items:
            db.add(PurchaseInvoiceItem(
                purchase_invoice_id=notice.id, product_id=item.product_id,
                description=item.description, quantity=item.quantity,
                unit_cost=item.unit_cost, line_total=item.line_total,
                product_code=item.product_code,
                unit_of_measure=item.unit_of_measure, tax_rate=item.tax_rate,
                commodity_type_code=item.commodity_type_code,
                statement_type=item.statement_type,
                discount_amount=item.discount_amount,
            ))

    invoice.status = DocumentStatus.VOIDED
    invoice.cancel_reason = reason
    db.flush()
    return {
        "notice_number": notice.invoice_number,
        "notice_id": notice.id,
        "original_number": invoice.invoice_number,
        "reversal_entry_id": entry_id,
        "period": period,
        "user_id": user_id,
    }
