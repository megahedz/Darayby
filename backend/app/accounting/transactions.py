"""
Where operational documents (invoices/payments/expenses) meet the
accounting engine. Each function here does exactly what spec §74 requires
for e.g. a sale: save the invoice row(s), then post the journal entry,
then link invoice.journal_entry_id back to it — all inside ONE DB
transaction (caller commits once; if anything raises, nothing is saved).
"""
from datetime import date
from decimal import Decimal
from typing import Optional

from sqlalchemy.orm import Session

from app.models.documents import (
    SalesInvoice, SalesInvoiceItem, PurchaseInvoice, PurchaseInvoiceItem,
    Payment, PaymentDirection, PaymentMethod,
    Expense, DocumentStatus,
)
from app.models.company import Company
from app.models.inventory import Product
from app.models.parties import Supplier
from app.accounting.numbering import next_sales_invoice_number, next_purchase_invoice_number
from app.accounting.inventory import receive_stock, consume_stock
from app.accounting.engine import AccountingService, AccountingError, money
from app.accounting.withholding import (
    withholding_for, withholding_allowed, withholding_blocked_reason,
    should_withhold, supplier_exempt_from_withholding,
    supplier_blocked_reason,
    SALE as WITHHOLDING_ON_SALE, PURCHASE as WITHHOLDING_ON_PURCHASE,
)


def _is_catalog_mode(db: Session, company_id: int) -> bool:
    """«وضع الأصناف»: تعريف الأصناف بدون جرد — الشركة تبيع/تشتري بالأصناف
    لكن بدون تتبع كميات أو منع البيع بأكتر من الرصيد."""
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    return bool(company and company.catalog_mode)


def _validate_products(db: Session, company_id: int, items: list[dict],
                       *, default: str = "selling") -> list[tuple[Optional[Product], Decimal, Decimal, str]]:
    """
    Resolve sale/purchase item rows into (product|None, quantity, unit_price,
    description) tuples. A row with product_id resolves to a real product
    checked against THIS company (spec §6 isolation); a row without product_id
    is a free-text service line — product=None and its `description` (or `name`)
    is required as the line label. Unit price defaults to the product's selling
    price on sales and its (weighted-average) purchase price on purchases when
    the caller omits it.
    """
    resolved: list[tuple[Optional[Product], Decimal, Decimal, str]] = []
    for item in items:
        product: Optional[Product]
        label: str
        if item.get("product_id") is not None:
            product = (
                db.query(Product)
                .filter(Product.id == item["product_id"], Product.company_id == company_id)
                .one_or_none()
            )
            if product is None:
                raise AccountingError("أحد المنتجات المحددة غير موجود في هذه الشركة.")
            label = item.get("description") or ""
        else:
            product = None  # service/free-text line — nothing to validate in catalog
            label = (item.get("description") or item.get("name") or "").strip()
            if not label:
                raise AccountingError("بند بدون صنف يحتاج وصفًا مكتوبًا.")
        quantity = Decimal(str(item["quantity"]))
        if quantity <= 0:
            raise AccountingError(f"كمية «{product.name if product else label}» يجب أن تكون أكبر من صفر.")
        unit_price = item.get("unit_price")
        if unit_price is None:
            fallback = product.selling_price if default == "selling" else product.purchase_price
            unit_price = money(fallback)
        else:
            unit_price = money(unit_price)
        resolved.append((product, quantity, unit_price, label))
    return resolved


def _apply_tax_fields(invoice, tax: Optional[dict]) -> None:
    """Copy the ETA declaration fields onto an invoice header (report data only)."""
    if not tax:
        return
    for key in ("tax_doc_type", "tax_type", "schedule_type", "statement_type",
                "destination", "wht_nature_code", "wht_deduction_type_code"):
        value = tax.get(key)
        if value is not None and value != "":
            setattr(invoice, key, value)


def _line_tax_fields(raw: Optional[dict]) -> dict:
    """Per-line declaration fields (product code, UoM, rate, commodity type…)."""
    if not raw:
        return {}
    out: dict = {}
    if raw.get("product_code"):
        out["product_code"] = str(raw["product_code"])[:50]
    if raw.get("unit_of_measure"):
        out["unit_of_measure"] = str(raw["unit_of_measure"])[:30]
    if raw.get("tax_rate") not in (None, ""):
        out["tax_rate"] = Decimal(str(raw["tax_rate"]))
    if raw.get("commodity_type_code") not in (None, ""):
        out["commodity_type_code"] = str(raw["commodity_type_code"])[:10]
    if raw.get("statement_type") not in (None, ""):
        out["statement_type"] = int(raw["statement_type"])
    return out


def _withholding_base_of(invoice, amount: Decimal,
                         withholding_base: Optional[Decimal]) -> Decimal:
    """أساس الخصم والإضافة = الصافي قبل ض.ق.م (قرار المالك 14/12/2026).

    الترتيب: المبلغ الصريح اللي العميل بعته، وبعده صافي الفاتورة المرفقة
    (subtotal قبل ض.ق.م)، وإلا المبلغ المدفوع نفسه لو مفيش فاتورة مربوطة.
    الأساس عمره ما يبقى شامل ض.ق.م — الضريبة على الدخل مش على القيمة المضافة.
    """
    if withholding_base is not None:
        base = money(Decimal(str(withholding_base)))
    elif invoice is not None:
        # سداد جزئي: الأساس بنسبة الجزء المسدد من إجمالي الفاتورة، عشان الخصم
        # ما يتحسبش على صافي أكبر من اللي اتدفع فعلًا.
        total = money(invoice.total) or money(invoice.subtotal)
        paid = money(amount)
        if total and paid < total:
            base = money(money(invoice.subtotal) * paid / total)
        else:
            base = money(invoice.subtotal)
    else:
        base = money(amount)
    if base < 0:
        raise AccountingError("أساس ضريبة الخصم لا يكون سالبًا.")
    if base > money(amount):
        raise AccountingError("أساس ضريبة الخصم أكبر من إجمالي المبلغ.")
    return base


def record_sale(
    db: Session, *, company_id: int, entry_date: date, amount: Decimal,
    is_credit: bool, method: str = "cash", customer_id: Optional[int] = None,
    vat_amount: Decimal = Decimal("0"), description: str = "بيع",
    items: Optional[list[dict]] = None,
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    tax: Optional[dict] = None,
    reference: Optional[str] = None,
    e_invoice_number: Optional[str] = None,
) -> SalesInvoice:
    """
    One sale = invoice + (optional) invoice items + stock consumption +
    journal entry, all inside the caller's single DB transaction (spec §74).
    `items` rows: {"product_id": int, "quantity": number, "unit_price": optional,
    "description": optional free text}. When items are given, `amount` must equal
    their line_total sum (the UI sends the same number it displays; mismatching
    is rejected rather than silently posting a different revenue than the
    invoice says).
    """
    if is_credit and customer_id is None:
        # spec §48: an invoice can't be "على الحساب" with no customer to owe it.
        raise AccountingError("البيع الآجل يجب أن يكون له عميل محدد.")

    catalog_mode = _is_catalog_mode(db, company_id)

    resolved_items: list[tuple[Product, Decimal, Decimal, Optional[str]]] = []
    if items:
        resolved_items = _validate_products(db, company_id, items, default="selling")
        items_total = sum((money(q * p) for _, q, p, _ in resolved_items), Decimal("0.00"))
        if items_total != money(amount):
            raise AccountingError(
                "إجمالي البنود لا يطابق إجمالي الفاتورة. حدّث الفاتورة وحاول مرة أخرى."
            )

    # ضريبة الخصم (قانون 91 لسنة 2005) تُحسب على المبلغ قبل ض.ق.م.
    wh_amount, wh_rate = withholding_for(amount, withholding_kind, withholding_rate)
    from app.accounting.chart_of_accounts import ensure_company_accounts
    if wh_amount > 0:
        ensure_company_accounts(db, company_id)

    # رقم الفاتورة الإلكترونية: اللي المستخدم كتبه، أو تسلسل الشركة لو سابه فاضي.
    from app.accounting.numbering import e_invoice_number_error, next_e_invoice_number
    e_number = (e_invoice_number or "").strip()
    if e_number:
        problem = e_invoice_number_error(db, company_id, e_number)
        if problem:
            raise AccountingError(problem)
    else:
        e_number = next_e_invoice_number(db, company_id)

    invoice = SalesInvoice(
        company_id=company_id,
        invoice_number=next_sales_invoice_number(db, company_id),
        e_invoice_number=e_number,
        invoice_date=entry_date,
        customer_id=customer_id,
        payment_method=PaymentMethod.BANK if method == "bank" else PaymentMethod.CASH,
        is_credit=1 if is_credit else 0,
        subtotal=amount,
        vat_amount=vat_amount,
        total=amount + vat_amount,
        withholding_kind=withholding_kind if wh_amount > 0 else None,
        withholding_rate=wh_rate,
        withholding_amount=wh_amount,
        reference=reference.strip()[:50] if reference and reference.strip() else None,
        status=DocumentStatus.CONFIRMED,
    )
    _apply_tax_fields(invoice, tax)
    db.add(invoice)
    db.flush()

    cogs_amount = Decimal("0")
    for idx, (product, quantity, unit_price, item_desc) in enumerate(resolved_items):
        raw_item = items[idx] if items and idx < len(items) else None
        db.add(SalesInvoiceItem(
            sales_invoice_id=invoice.id, product_id=product.id if product else None,
            description=item_desc or None, quantity=quantity, unit_price=unit_price,
            line_total=money(quantity * unit_price),
            **_line_tax_fields(raw_item),
        ))
        # Stock is consumed even when inventory_enabled is off at company level:
        # if the user picked a product, stock correctness is the source of COGS.
        # EXCEPT in catalog_mode («وضع الأصناف») or for free-text service lines
        # (product=None): no stock, no COGS — pure revenue.
        if product is not None and not catalog_mode:
            cogs_amount += consume_stock(
                db, company_id=company_id, entry_date=entry_date, product=product,
                quantity=quantity, reference_type="sale", reference_id=invoice.id,
            )

    # ضريبة الخصم مش بتترحّل وقت الفاتورة — العميل بيخصمها عند التحصيل
    # (سند القبض)، فالقيد هنا بلا سطر WHT. النسبة محفوظة على الفاتورة
    # للقراءة والتقارير بس (السلوك الجديد — البند 5).
    entry = AccountingService.create_sale(
        db, company_id=company_id, entry_date=entry_date, amount=amount,
        is_credit=is_credit, method=method, vat_amount=vat_amount,
        cogs_amount=cogs_amount if cogs_amount > 0 else None,
        customer_id=customer_id, reference_id=invoice.id, description=description,
    )
    invoice.journal_entry_id = entry.id
    db.flush()
    return invoice


def record_purchase(
    db: Session, *, company_id: int, entry_date: date, amount: Decimal,
    is_credit: bool, method: str = "cash", supplier_id: Optional[int] = None,
    vat_amount: Decimal = Decimal("0"), goes_to_inventory: bool = False,
    description: str = "شراء",
    items: Optional[list[dict]] = None,
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    supplier_invoice_no: Optional[str] = None,
    tax: Optional[dict] = None,
    reference: Optional[str] = None,
    apply_vat: bool = True,
) -> PurchaseInvoice:
    """`apply_vat=False` (البند 1): الضريبة = صفر، مفيش سطر VAT_INPUT، والفاتورة
    تُعلَّم `vat_applied = false` وتُستبعد من إقرار مشتريات ض.ق.م — نفس آلية
    مورد «بدون فاتورة»، بدون تكرار المنطق (الاستبعاد في tax_returns).

    No items  → behaves exactly as before: one amount, debited to Inventory
                (goes_to_inventory=true) or straight to COGS (false).
    With items → each line receives stock at its unit cost and re-computes the
                weighted average; the journal debits INVENTORY for the total
                (stock physically arrived, so the inventory account must fund
                it — spec §71 assumption). Items + goes_to_inventory=false is
                rejected instead of silently skipping the stock receipt.
    """
    if is_credit and supplier_id is None:
        raise AccountingError("الشراء الآجل يجب أن يكون له مورد محدد.")

    catalog_mode = _is_catalog_mode(db, company_id)

    # مورد بدون فاتورة ضريبية (قرار المالك): المصروف بيتسجل «مصروف غير مؤيد
    # بمستندات» — لا ض.ق.م، لا مخزون، ومش بيدخل أي إقرار ضريبي.
    supplier = None
    if supplier_id is not None:
        from app.models.parties import Supplier
        supplier = (
            db.query(Supplier)
            .filter(Supplier.id == supplier_id, Supplier.company_id == company_id)
            .one_or_none()
        )
    no_invoice = bool(
        supplier is not None
        and (getattr(supplier, "supplier_kind", None) or "registered") == "no_invoice"
    )
    if no_invoice:
        if money(vat_amount) != 0:
            raise AccountingError(
                "المورد من نوع «بدون فاتورة»: الضريبة ما تتسجلش على مشترياته — "
                "بتتسجل مصروف غير مؤيد ومش هتدخل أي إقرار ضريبي."
            )
        vat_amount = Decimal("0.00")
        goes_to_inventory = False

    resolved_items: list[tuple[Product, Decimal, Decimal, Optional[str]]] = []
    if items:
        if not goes_to_inventory and not catalog_mode and not no_invoice:
            raise AccountingError(
                "شراء منتجات محددة يُرحَّل تكلفتها تلقائيًا — لا يمكن تسجيله كمصروف مباشر."
            )
        resolved_items = _validate_products(db, company_id, items, default="purchase")
        items_total = sum((money(q * p) for _, q, p, _ in resolved_items), Decimal("0.00"))
        if items_total != money(amount):
            raise AccountingError(
                "إجمالي البنود لا يطابق إجمالي الفاتورة. حدّث الفاتورة وحاول مرة أخرى."
            )

    # «تطبيق ض.ق.م؟» مقفول → لا ضريبة ولا سطر VAT_INPUT (البند 1).
    if not apply_vat:
        vat_amount = Decimal("0.00")

    # الخصم والإضافة بيتحسب وقت السداد (سند الصرف) مش وقت الفاتورة (البند 5).
    # النسبة بتتحفظ على الفاتورة كنية خصم، والقيد بيتعمل في record_supplier_payment.
    wh_amount, wh_rate = withholding_for(amount, withholding_kind, withholding_rate)
    if wh_amount > 0 and supplier_id is not None:
        # سداد مورد مستثنى (دفعات/نموذج 8): مفيش خصم من المورد ده أصلًا.
        supplier = (
            db.query(Supplier)
            .filter(Supplier.id == supplier_id, Supplier.company_id == company_id)
            .one_or_none()
        )
        if supplier_exempt_from_withholding(supplier):
            raise AccountingError(supplier_blocked_reason(supplier))

    invoice = PurchaseInvoice(
        company_id=company_id,
        invoice_number=next_purchase_invoice_number(db, company_id),
        invoice_date=entry_date,
        supplier_id=supplier_id,
        payment_method=PaymentMethod.BANK if method == "bank" else PaymentMethod.CASH,
        is_credit=1 if is_credit else 0,
        subtotal=amount,
        vat_amount=vat_amount,
        total=amount + vat_amount,
        withholding_kind=withholding_kind if wh_amount > 0 else None,
        withholding_rate=wh_rate,
        withholding_amount=wh_amount,
        supplier_invoice_no=supplier_invoice_no.strip()[:50] if supplier_invoice_no and supplier_invoice_no.strip() else None,
        reference=reference.strip()[:50] if reference and reference.strip() else None,
        status=DocumentStatus.CONFIRMED,
    )
    _apply_tax_fields(invoice, tax)
    invoice.vat_applied = bool(apply_vat)
    if no_invoice:
        # مش مستند ضريبي: الضريبة صفر والحساب مصروف.
        invoice.vat_amount = Decimal("0.00")
        invoice.destination = "expense"
    if not apply_vat:
        invoice.vat_amount = Decimal("0.00")
    db.add(invoice)
    db.flush()

    for idx, (product, quantity, unit_cost, item_desc) in enumerate(resolved_items):
        raw_item = items[idx] if items and idx < len(items) else None
        db.add(PurchaseInvoiceItem(
            purchase_invoice_id=invoice.id, product_id=product.id if product else None,
            description=item_desc or None, quantity=quantity, unit_cost=unit_cost,
            line_total=money(quantity * unit_cost),
            discount_amount=(money(raw_item["discount_amount"])
                             if raw_item and raw_item.get("discount_amount") not in (None, "") else Decimal("0.00")),
            **_line_tax_fields(raw_item),
        ))
        # In catalog_mode or for free-text service lines (product=None) the
        # purchase books straight to COGS — no stock is received.
        if product is not None and not catalog_mode and not no_invoice:
            receive_stock(
                db, company_id=company_id, entry_date=entry_date, product=product,
                quantity=quantity, unit_cost=unit_cost,
                reference_type="purchase", reference_id=invoice.id,
            )

    if no_invoice:
        from app.accounting.erp_posting import undocumented_purchase
        # الحساب بالدور UNDOCUMENTED_EXPENSE — لا كود مكتوب هنا.
        entry = undocumented_purchase(
            db, company_id=company_id, entry_date=entry_date, amount=amount,
            is_credit=is_credit, method=method, supplier_id=supplier_id,
            withholding=wh_amount, reference_id=invoice.id, description=description,
        )
    else:
        # ضريبة الخصم مش بتترحّل وقت الشراء — بنخصمها من المورد عند السداد
        # (سند الصرف)، فالقيد هنا بلا سطر WHT (البند 5).
        entry = AccountingService.create_purchase(
            db, company_id=company_id, entry_date=entry_date, amount=amount,
            is_credit=is_credit, method=method, vat_amount=invoice.vat_amount,
            # catalog_mode: named items are a definition catalog — the amount books
            # to COGS (like a plain service purchase), not into inventory stock.
            goes_to_inventory=goes_to_inventory and not catalog_mode,
            supplier_id=supplier_id, reference_id=invoice.id, description=description,
        )
    invoice.journal_entry_id = entry.id
    db.flush()
    return invoice


def record_customer_payment(
    db: Session, *, company_id: int, entry_date: date, amount: Decimal,
    customer_id: int, method: str = "cash", description: str = "تحصيل من عميل",
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    withholding_base: Optional[Decimal] = None,
    invoice_id: Optional[int] = None,
) -> Payment:
    """تحصيل من عميل: الخصم والإضافة بيتحسب هنا فقط، وقت التحصيل.

    `amount` = إجمالي التحصيل (قبل الخصم)، و`withholding_base` = الصافي قبل
    ض.ق.م اللي الخصم بيتحسب عليه. لو مش مبعوت والمبلغ مربوط بفاتورة، الأساس
    بيبقى صافي الفاتورة (subtotal) مش إجماليها. العميل هو اللي بيخصم،
    فبنسجّل WHT_RECEIVABLE.
    """
    invoice = None
    if invoice_id is not None:
        invoice = (db.query(SalesInvoice)
                   .filter(SalesInvoice.id == invoice_id,
                           SalesInvoice.company_id == company_id)
                   .one_or_none())
    wh_base = _withholding_base_of(invoice, amount, withholding_base)
    wh_amount, _wh_rate = withholding_for(wh_base, withholding_kind, withholding_rate)
    if wh_amount > 0:
        # العميل هو اللي بيخصم: هنا بس تنطبق استثناءات الدفعات/نموذج 8.
        company = db.query(Company).filter(Company.id == company_id).one()
        if not withholding_allowed(company, WITHHOLDING_ON_SALE):
            raise AccountingError(
                withholding_blocked_reason(company, WITHHOLDING_ON_SALE))

    payment = Payment(
        company_id=company_id, payment_date=entry_date, direction=PaymentDirection.FROM_CUSTOMER,
        customer_id=customer_id, method=PaymentMethod.BANK if method == "bank" else PaymentMethod.CASH,
        amount=amount, status=DocumentStatus.CONFIRMED,
        applied_invoice_id=invoice_id,
    )
    db.add(payment)
    db.flush()

    entry = AccountingService.create_customer_payment(
        db, company_id=company_id, entry_date=entry_date, amount=amount,
        customer_id=customer_id, method=method, reference_id=payment.id, description=description,
        withholding_amount=wh_amount,
    )
    payment.journal_entry_id = entry.id
    db.flush()
    return payment


def record_supplier_payment(
    db: Session, *, company_id: int, entry_date: date, amount: Decimal,
    supplier_id: int, method: str = "cash", description: str = "سداد لمورد",
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    withholding_base: Optional[Decimal] = None,
    supplier_invoice_no: Optional[str] = None,
    wht_nature_code: Optional[int] = None,
    wht_deduction_type_code: Optional[int] = None,
    invoice_id: Optional[int] = None,
) -> Payment:
    """سداد لمورد: بنخصم منه الخصم والإضافة هنا فقط، وقت السداد.

    القيد: Dr AP بالإجمالي / Cr cash-bank الصافي + Cr WHT_PAYABLE المخصوم،
    وبيتولّد صف نموذج 41 من نفس الدفعة (مش من الفاتورة).
    أساس الخصم هو الصافي قبل ض.ق.م: المبلغ المبعوت صريحًا، أو صافي الفاتورة
    المربوطة بالدفعة، وإلا مبلغ السداد نفسه.
    """
    invoice = None
    if invoice_id is not None:
        invoice = (db.query(PurchaseInvoice)
                   .filter(PurchaseInvoice.id == invoice_id,
                           PurchaseInvoice.company_id == company_id)
                   .one_or_none())
    wh_base = _withholding_base_of(invoice, amount, withholding_base)
    wh_amount, wh_rate = withholding_for(wh_base, withholding_kind, withholding_rate)
    supplier = (
        db.query(Supplier)
        .filter(Supplier.id == supplier_id, Supplier.company_id == company_id)
        .one_or_none()
    )
    if wh_amount > 0:
        # إحنا اللي بنخصم من المورد — نظام الشركة ما بيأثرش، لكن استثناء
        # المورد نفسه (دفعات/نموذج 8) بيوقف الخصم عنه.
        company = db.query(Company).filter(Company.id == company_id).one()
        if not should_withhold(company, supplier, WITHHOLDING_ON_PURCHASE):
            raise AccountingError(supplier_blocked_reason(supplier))
    if wh_amount > amount:
        raise AccountingError("ضريبة الخصم أكبر من إجمالي السداد.")

    payment = Payment(
        company_id=company_id, payment_date=entry_date, direction=PaymentDirection.TO_SUPPLIER,
        supplier_id=supplier_id, method=PaymentMethod.BANK if method == "bank" else PaymentMethod.CASH,
        amount=amount, status=DocumentStatus.CONFIRMED,
        applied_invoice_id=invoice_id,
    )
    db.add(payment)
    db.flush()

    entry = AccountingService.create_supplier_payment(
        db, company_id=company_id, entry_date=entry_date, amount=amount,
        supplier_id=supplier_id, method=method, reference_id=payment.id, description=description,
        withholding_amount=wh_amount,
    )
    payment.journal_entry_id = entry.id

    if wh_amount > 0:
        # صف نموذج 41 من سند الصرف — مصدره الدفعة لا الفاتورة.
        from app.models.tax import WhtDeduction
        base = wh_base
        db.add(WhtDeduction(
            company_id=company_id,
            party_id=supplier_id,
            payee_tax_reg_no=(getattr(supplier, "tax_reg_no", None)
                              or getattr(supplier, "tax_id", None) or None),
            payee_national_id=getattr(supplier, "national_id_or_passport", None),
            payee_name=getattr(supplier, "name", None),
            payee_address=getattr(supplier, "address", None),
            transaction_date=entry_date,
            transaction_nature_code=wht_nature_code,
            gross_amount=base,
            deduction_type_code=wht_deduction_type_code,
            rate_pct=wh_rate,
            withheld_amount=wh_amount,
            net_amount=base - wh_amount,
            deducted_date=entry_date,
            source_document_id=payment.id,
            source_kind="payment",
            journal_entry_id=entry.id,
            period=entry_date.strftime("%Y-%m"),
            status="draft",
        ))
    db.flush()
    return payment


def record_expense(
    db: Session, *, company_id: int, entry_date: date, amount: Decimal,
    expense_account_code: str, method: str = "cash", category_id: Optional[int] = None,
    notes: Optional[str] = None, description: str = "مصروف",
) -> Expense:
    expense = Expense(
        company_id=company_id, expense_date=entry_date, category_id=category_id,
        method=PaymentMethod.BANK if method == "bank" else PaymentMethod.CASH,
        amount=amount, notes=notes, status=DocumentStatus.CONFIRMED,
    )
    db.add(expense)
    db.flush()

    entry = AccountingService.create_expense(
        db, company_id=company_id, entry_date=entry_date, amount=amount,
        expense_account_code=expense_account_code, method=method,
        reference_id=expense.id, description=description,
    )
    expense.journal_entry_id = entry.id
    db.flush()
    return expense
