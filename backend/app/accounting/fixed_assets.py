"""سجل الأصول الثابتة: عدة أصول، فئات، وإهلاك بالقسط الثابت.

الفئة دور نظام (system_role) زي FA_VEHICLES — منها بنجيب حساب الأصل وحساب
مجمع الإهلاك، فمفيش أكواد ثابتة. الشراء بيترحّل قيد (أصل مدين / خزينة أو بنك
دائن)، والأصل الجاي مع الأرصدة الافتتاحية بيتسجل في السجل من غير قيد جديد.
الإهلاك بالقسط الثابت: (التكلفة − قيمة الإنقاذ) ÷ (العمر بالسنين × 12) شهريًا،
ويتوقف عند استنفاد القيمة القابلة للإهلاك — القيد Dr مصروف الإهلاك /
Cr مجمع الإهلاك.
"""
from __future__ import annotations

from datetime import date
from decimal import Decimal, ROUND_HALF_UP
from typing import Optional

from sqlalchemy.orm import Session

from app.models.company import Company
from app.models.operations import FixedAsset
from app.models.parties import Supplier
from app.accounting.erp_chart import account_by_role
from app.accounting.erp_posting import ErpLedger, ErpLine, ErpPostingError, depreciate, money
from app.accounting.periods import ensure_period_open

TWOPLACES = Decimal("0.01")

# الفئات المعروضة في الواجهة: الدور ← الاسم العربي.
ASSET_CATEGORIES: dict[str, str] = {
    "FA_BUILDINGS": "مباني وإنشاءات",
    "FA_MACHINERY": "آلات ومعدات",
    "FA_VEHICLES": "وسائل نقل وانتقال",
    "FA_FURNITURE": "أثاث ومفروشات",
    "FA_IT": "أجهزة حاسب آلي",
    "FA_TOOLS": "عدد وأدوات",
    "FA_LEASEHOLD": "تحسينات في أماكن مستأجرة",
    "FA_ROU": "أصول حق الانتفاع",
    "FA_LAND": "أراضي (لا تُستهلك)",
    "FA_CWIP": "مشروعات تحت التنفيذ (لا تُستهلك)",
}

NON_DEPRECIABLE = {"FA_LAND", "FA_CWIP"}

# مصدر الدفع: الاسم اللي الواجهة بتبعته ← دور الحساب الدائن.
# "supplier" مش هنا: الآجل بيروح على حساب الموردين بالمتبقي.
PAYMENT_SOURCES = {"cash": "CASH", "bank": "BANK"}


class FixedAssetError(ValueError):
    """بيانات أصل غير صالحة أو حالة تمنع الترحيل."""


def _dec(value) -> Decimal:
    if isinstance(value, float):
        value = str(value)
    return Decimal(value or 0).quantize(TWOPLACES, rounding=ROUND_HALF_UP)


def monthly_depreciation(asset: FixedAsset) -> Decimal:
    """قسط الإهلاك الشهري بالقسط الثابت (صفر لو الأصل لا يُستهلك)."""
    if asset.category in NON_DEPRECIABLE or not asset.useful_life_years:
        return Decimal("0.00")
    depreciable = _dec(asset.cost) - _dec(asset.salvage_value)
    if depreciable <= 0:
        return Decimal("0.00")
    months = Decimal(asset.useful_life_years) * Decimal(12)
    return (depreciable / months).quantize(TWOPLACES, rounding=ROUND_HALF_UP)


def book_value(asset: FixedAsset) -> Decimal:
    return _dec(asset.cost) - _dec(asset.accumulated_depreciation)


def asset_row(asset: FixedAsset) -> dict:
    return {
        "id": asset.id,
        "name": asset.name,
        "category": asset.category,
        "category_label": ASSET_CATEGORIES.get(asset.category, asset.category),
        "acquisition_date": asset.acquisition_date.isoformat(),
        "cost": str(_dec(asset.cost)),
        "salvage_value": str(_dec(asset.salvage_value)),
        "useful_life_years": asset.useful_life_years,
        "accumulated_depreciation": str(_dec(asset.accumulated_depreciation)),
        "book_value": str(book_value(asset)),
        "monthly_depreciation": str(monthly_depreciation(asset)),
        "depreciable": asset.category not in NON_DEPRECIABLE and bool(asset.useful_life_years),
        "is_opening": bool(asset.is_opening),
        "from_code": asset.from_code or "",
        "notes": asset.notes,
        "journal_entry_id": asset.journal_entry_id,
    }


def create_asset(
    db: Session,
    *,
    company_id: int,
    name: str,
    cost,
    acquisition_date: date,
    category: str = "FA_MACHINERY",
    source: str = "cash",
    useful_life_years: Optional[int] = None,
    salvage_value=0,
    notes: Optional[str] = None,
    is_opening: bool = False,
    supplier_id: Optional[int] = None,
    paid_now=0,
    payment_source: str = "cash",
    vat_rate=0,
    price_includes_vat: bool = False,
) -> FixedAsset:
    """تسجيل أصل جديد.

    مصادر الشراء: الخزينة، البنك، أو مورد آجل (البند 20-3). الآجل يقبل دفعة
    الآن من الخزينة/البنك والباقي على حساب الموردين، فالأصل يظهر في كشف
    حساب المورد ويدخل في الدفع اللاحق. الضريبة (لو الشركة مسجلة) تسجل
    ضريبة مدخلات على حساب VAT_INPUT، واحتسابها من السعر شامل أو غير شامل.
    الأصل الافتتاحي يُسجَّل في السجل فقط لأن قيد الأرصدة الافتتاحية يغطيه.
    """
    name = (name or "").strip()
    if not name:
        raise FixedAssetError("اسم الأصل مطلوب.")
    category = (category or "").strip().upper()
    if category not in ASSET_CATEGORIES:
        raise FixedAssetError("فئة الأصل غير معروفة — اختر فئة من القائمة.")
    cost = _dec(cost)
    if cost <= 0:
        raise FixedAssetError("تكلفة الأصل لازم تكون أكبر من صفر.")
    salvage = _dec(salvage_value)
    if salvage < 0 or salvage >= cost:
        raise FixedAssetError("قيمة الإنقاذ لازم تكون بين صفر وتكلفة الأصل.")
    if category not in NON_DEPRECIABLE:
        if not useful_life_years or useful_life_years <= 0:
            raise FixedAssetError("حدد العمر الافتراضي بالسنين لهذا الأصل.")
        if useful_life_years > 100:
            raise FixedAssetError("العمر الافتراضي أكبر من المعقول — راجع الرقم.")
    else:
        useful_life_years = None

    ensure_period_open(db, company_id, acquisition_date)

    journal_entry_id = None
    from_code = ""
    if not is_opening:
        source = (source or "cash").strip().lower()

        # ضريبة المدخلات: net = تكلفة الأصل بلا ضريبة (هي اللي تتحسب عليها
        # الإهلاك)، وvat = ضريبة المدخلات المنفصلة.
        rate = _dec(vat_rate)
        if rate < 0 or rate > 100:
            raise FixedAssetError("نسبة الضريبة غير معقولة.")
        net = cost
        vat = Decimal("0.00")
        if rate > 0:
            company = db.query(Company).filter(Company.id == company_id).one_or_none()
            if company is None or not company.vat_registered:
                raise FixedAssetError(
                    "الشركة غير مسجلة في ض.ق.م — مفيش ضريبة على شراء الأصل."
                )
            if price_includes_vat:
                net = (cost * Decimal(100) / (Decimal(100) + rate)).quantize(
                    TWOPLACES, rounding=ROUND_HALF_UP)
                vat = cost - net
            else:
                vat = (cost * rate / Decimal(100)).quantize(
                    TWOPLACES, rounding=ROUND_HALF_UP)
        total = net + vat

        lines: list[ErpLine] = [ErpLine(role=category, debit=net)]
        if vat > 0:
            lines.append(ErpLine(role="VAT_INPUT", debit=vat))

        if source == "supplier":
            if supplier_id is None:
                raise FixedAssetError("اختر المورد اللي اشتريت منه الأصل.")
            supplier = (
                db.query(Supplier)
                .filter(Supplier.id == supplier_id, Supplier.company_id == company_id)
                .one_or_none()
            )
            if supplier is None:
                raise FixedAssetError("المورد غير موجود في هذه الشركة.")
            paid = _dec(paid_now)
            if paid < 0 or paid > total:
                raise FixedAssetError(
                    "المدفوع الآن لازم يكون بين صفر وإجمالي قيمة الأصل بالضريبة."
                )
            remaining = total - paid
            if remaining > 0:
                lines.append(ErpLine(role="AP_CONTROL", credit=remaining,
                                     supplier_id=supplier_id))
            if paid > 0:
                pay_role = PAYMENT_SOURCES.get((payment_source or "cash").strip().lower())
                if pay_role is None:
                    raise FixedAssetError("المدفوع الآن يكون من الخزينة أو البنك.")
                lines.append(ErpLine(role=pay_role, credit=paid))
            from_code = account_by_role(db, company_id, "AP_CONTROL").code
        else:
            role = PAYMENT_SOURCES.get(source)
            if role is None:
                raise FixedAssetError("مصدر الدفع لازم يكون الخزينة أو البنك.")
            lines.append(ErpLine(role=role, credit=total))
            from_code = account_by_role(db, company_id, role).code

        cost = net
        try:
            entry = ErpLedger.post(
                db, company_id=company_id, entry_date=acquisition_date,
                reference_type="fixed_asset",
                description=f"شراء أصل ثابت: {name}",
                lines=lines,
            )
        except ErpPostingError as e:
            raise FixedAssetError(str(e)) from e
        journal_entry_id = entry.id

    asset = FixedAsset(
        company_id=company_id, name=name, notes=(notes or None),
        acquisition_date=acquisition_date, cost=cost, from_code=from_code,
        journal_entry_id=journal_entry_id, category=category,
        useful_life_years=useful_life_years, salvage_value=salvage,
        accumulated_depreciation=Decimal("0.00"), is_opening=is_opening,
    )
    db.add(asset)
    db.flush()
    return asset


def depreciate_asset(
    db: Session,
    *,
    company_id: int,
    asset: FixedAsset,
    months: int = 1,
    entry_date: Optional[date] = None,
):
    """ترحيل إهلاك `months` شهرًا (بحد أقصى المتبقي). يرجّع (قيد، مبلغ)."""
    if asset.category in NON_DEPRECIABLE:
        raise FixedAssetError("هذا الأصل لا يُستهلك (أرض أو مشروع تحت التنفيذ).")
    monthly = monthly_depreciation(asset)
    if monthly <= 0:
        raise FixedAssetError("حدد العمر الافتراضي أولًا حتى يُحسب الإهلاك.")
    if months < 1:
        raise FixedAssetError("عدد الشهور لازم يكون شهرًا واحدًا على الأقل.")
    remaining = book_value(asset) - _dec(asset.salvage_value)
    if remaining <= 0:
        raise FixedAssetError("الأصل مهلوك بالكامل — مفيش إهلاك إضافي.")
    amount = min(monthly * months, remaining)
    entry_date = entry_date or date.today()
    ensure_period_open(db, company_id, entry_date)
    try:
        entry = depreciate(
            db, company_id=company_id, entry_date=entry_date, amount=amount,
            fa_role=asset.category, reference_id=asset.id,
            description=f"إهلاك أصل ثابت: {asset.name}",
        )
    except ErpPostingError as e:
        raise FixedAssetError(str(e)) from e
    asset.accumulated_depreciation = _dec(asset.accumulated_depreciation) + money(amount)
    db.flush()
    return entry, money(amount)


__all__ = [
    "ASSET_CATEGORIES", "NON_DEPRECIABLE", "PAYMENT_SOURCES", "FixedAssetError",
    "monthly_depreciation", "book_value", "asset_row", "create_asset",
    "depreciate_asset",
]
