"""البند 18-C: الجرد بالباركود ومطابقة المخزون مع الأستاذ.

الجرد يسوّي رصيد الصنف على الكمية المعدودة فعلًا، ويسجّل الفرق كقيد واحد
لكل صنف (زيادة أو نقص) على دور «فروق جرد وتسويات مخزون» في شجرة الأستاذ،
مع حركة مخزون ADJUSTMENT في سجل الحركات — فالكمية والقيمة والأستاذ
يتحركوا مع بعض في نفس المعاملة.
"""
from datetime import date
from decimal import Decimal, ROUND_HALF_UP
from typing import Optional

from sqlalchemy.orm import Session

from app.accounting.erp_chart import account_by_role
from app.accounting.erp_posting import ErpLedger, ErpLine
from app.accounting.reports import party_ledger_balance
from app.models.inventory import Product, StockMovement, StockMovementType

QTY_PLACES = Decimal("0.001")
MONEY_PLACES = Decimal("0.01")
INVENTORY_CODE = "1400"
INVENTORY_ROLE = "INVENTORY"
VARIANCE_ROLE = "INVENTORY_ADJ"


def _q(value, places: Decimal) -> Decimal:
    return Decimal(value).quantize(places, rounding=ROUND_HALF_UP)


def stock_value(db: Session, company_id: int) -> Decimal:
    """قيمة المخزون الحالية بتكلفة المتوسط المرجح (نفس منطق تقرير المخزون)."""
    products = (
        db.query(Product)
        .filter(Product.company_id == company_id, Product.deleted_at.is_(None))
        .all()
    )
    return _q(sum((Decimal(p.current_stock or 0) * Decimal(p.purchase_price or 0)
                   for p in products), Decimal("0")), MONEY_PLACES)


def ledger_inventory_value(db: Session, company_id: int) -> Decimal:
    """رصيد المخزون في الأستاذ من الشجرة القديمة (1400) والجديدة (دور INVENTORY).

    بعض الشركات قيودها على 1400 والبعض على حساب الدور بعد زرع شجرة الأدوار،
    فالمطابقة تجمع الاثنين — نفس منطق `_vat_due` للفترة الانتقالية.
    """
    total = party_ledger_balance(db, company_id, INVENTORY_CODE)
    try:
        role_account = account_by_role(db, company_id, INVENTORY_ROLE)
    except ValueError:
        return total
    if role_account.code != INVENTORY_CODE:
        total += party_ledger_balance(db, company_id, role_account.code)
    return total


def reconciliation(db: Session, company_id: int) -> dict:
    """مطابقة رصيد حساب المخزون في الأستاذ مع قيمة الأصناف في النظام.

    الفرق المتوقع صفر: كل شراء/بيع/افتتاحي بيرحّل على نفس الحساب ويكتب
    `current_stock`. فرق غير صفر معناه حركة قديمة أو تعديل يدوي محتاج مراجعة.
    """
    ledger = _q(ledger_inventory_value(db, company_id), MONEY_PLACES)
    stock = stock_value(db, company_id)
    products = (
        db.query(Product)
        .filter(Product.company_id == company_id, Product.deleted_at.is_(None))
        .order_by(Product.name)
        .all()
    )
    return {
        "ledger_value": str(ledger),
        "stock_value": str(stock),
        "difference": str(_q(ledger - stock, MONEY_PLACES)),
        "items": [{
            "product_id": p.id,
            "name": p.name,
            "current_stock": str(_q(p.current_stock or 0, QTY_PLACES)),
            "avg_cost": str(_q(p.purchase_price or 0, MONEY_PLACES)),
            "stock_value": str(_q(Decimal(p.current_stock or 0) * Decimal(p.purchase_price or 0),
                                  MONEY_PLACES)),
        } for p in products],
    }


def movements(db: Session, company_id: int, limit: int = 200) -> list[dict]:
    """آخر حركات المخزون — شراء/بيع/تسوية — باسم الصنف وتكلفة الوقت."""
    labels = {
        StockMovementType.PURCHASE_IN: "شراء",
        StockMovementType.SALE_OUT: "بيع",
        StockMovementType.ADJUSTMENT: "تسوية جرد",
    }
    rows = (
        db.query(StockMovement, Product.name, Product.unit)
        .outerjoin(Product, Product.id == StockMovement.product_id)
        .filter(StockMovement.company_id == company_id)
        .order_by(StockMovement.movement_date.desc(), StockMovement.id.desc())
        .limit(limit)
        .all()
    )
    return [{
        "id": m.id,
        "date": m.movement_date.isoformat(),
        "product_id": m.product_id,
        "name": name or "-",
        "unit": unit or "",
        "kind": m.movement_type.value,
        "kind_label": labels.get(m.movement_type, "حركة"),
        "quantity": str(_q(m.quantity or 0, QTY_PLACES)),
        "unit_cost": str(_q(m.unit_cost or 0, MONEY_PLACES)),
        "value": str(_q(Decimal(m.quantity or 0) * Decimal(m.unit_cost or 0), MONEY_PLACES)),
        "reference_type": m.reference_type,
    } for m, name, unit in rows]


def apply_stocktake(db: Session, *, company_id: int, entry_date: date,
                    counts: list[dict], description_prefix: str = "جرد") -> dict:
    """يسوّي الرصيد على الكميات المعدودة ويرحّل فرق الجرد.

    `counts`: [{"product_id": 1, "counted_qty": "12.5"}]. الكمية السالبة أو
    صنف خارج الشركة يوقف العملية كلها (مفيش تسوية جزئية صامتة).
    """
    adjusted = 0
    unchanged = 0
    gain_value = Decimal("0")
    loss_value = Decimal("0")

    for row in counts:
        product_id = row.get("product_id")
        raw_counted = row.get("counted_qty")
        if raw_counted is None or str(raw_counted).strip() == "":
            raise ValueError("الكمية المعدودة مطلوبة لكل صنف.")
        counted = _q(str(raw_counted), QTY_PLACES)
        if counted < 0:
            raise ValueError("الكمية المعدودة لا تكون سالبة.")
        product = (
            db.query(Product)
            .filter(Product.company_id == company_id,
                    Product.id == product_id,
                    Product.deleted_at.is_(None))
            .one_or_none()
        )
        if product is None:
            raise ValueError("صنف في الجرد غير موجود في هذه الشركة.")

        current = _q(product.current_stock or 0, QTY_PLACES)
        diff = _q(counted - current, QTY_PLACES)
        if diff == 0:
            unchanged += 1
            continue

        avg = _q(product.purchase_price or 0, MONEY_PLACES)
        value = _q(abs(diff) * avg, MONEY_PLACES)
        product.current_stock = counted
        db.add(StockMovement(
            company_id=company_id, product_id=product.id, movement_date=entry_date,
            movement_type=StockMovementType.ADJUSTMENT, quantity=abs(diff),
            unit_cost=avg, reference_type="stocktake", reference_id=None,
        ))
        if value > 0:
            if diff > 0:
                gain_value += value
                lines = [
                    ErpLine(role=INVENTORY_ROLE, debit=value),
                    ErpLine(role=VARIANCE_ROLE, credit=value),
                ]
                text = f"{description_prefix} — زيادة في {product.name}"
            else:
                loss_value += value
                lines = [
                    ErpLine(role=VARIANCE_ROLE, debit=value),
                    ErpLine(role=INVENTORY_ROLE, credit=value),
                ]
                text = f"{description_prefix} — نقص في {product.name}"
            ErpLedger.post(
                db, company_id=company_id, entry_date=entry_date,
                reference_type="stocktake", description=text, lines=lines,
            )
        adjusted += 1

    return {
        "adjusted": adjusted,
        "unchanged": unchanged,
        "gain_value": str(_q(gain_value, MONEY_PLACES)),
        "loss_value": str(_q(loss_value, MONEY_PLACES)),
    }
