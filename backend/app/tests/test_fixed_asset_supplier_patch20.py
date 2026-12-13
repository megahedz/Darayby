"""البند 20-3 — شراء أصل ثابت من مورد بالآ جل.

يتحقق من:
  * آجل كامل: مدين الأصل / دائن حساب الموردين بالمتبقي، والسطر مربوط بالمورد.
  * دفع جزئي الآن: المتتقي على المورد والباقي على الخزينة/البنك.
  * رفض مورد من شركة تانية.
  * ضريبة المدخلات على الأصل (شامل/غير شامل)، ورفضها لشركة غير مسجلة.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from sqlalchemy.orm import Session

from app.accounting.erp_reports import role_balance
from app.accounting.fixed_assets import FixedAssetError, create_asset
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.journal import JournalEntry, JournalEntryLine
from app.models.parties import Supplier


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


def _company(db, name="شركة الأصول 20", vat_registered=False):
    from app.accounting.erp_chart import seed_erp_chart
    c = Company(name=name, currency="EGP", vat_registered=vat_registered)
    db.add(c)
    db.flush()
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _supplier(db, company_id, name="مورد الأصول"):
    s = Supplier(company_id=company_id, name=name)
    db.add(s)
    db.commit()
    return s


def test_full_credit_asset_purchase_posts_to_supplier(db):
    company = _company(db)
    supplier = _supplier(db, company.id)
    asset = create_asset(
        db, company_id=company.id, name="مكبس هيدروليكي", cost=D("5000"),
        acquisition_date=date(2026, 12, 1), category="FA_MACHINERY",
        source="supplier", supplier_id=supplier.id, useful_life_years=5,
    )
    db.commit()

    assert D(str(asset.cost)) == D("5000.00")
    assert role_balance(db, company.id, "FA_MACHINERY") == D("5000.00")
    assert role_balance(db, company.id, "AP_CONTROL") == D("5000.00")

    # السطر مربوط بالمورد، فالأصل يظهر في كشف حسابه ويدخل الدفع اللاحق.
    credit_line = (
        db.query(JournalEntryLine)
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .filter(JournalEntry.company_id == company.id,
                JournalEntry.reference_type == "fixed_asset")
        .filter(JournalEntryLine.supplier_id == supplier.id)
        .one()
    )
    assert D(str(credit_line.credit)) == D("5000.00")
    assert asset.journal_entry_id is not None


def test_partial_payment_splits_supplier_and_cash(db):
    company = _company(db)
    supplier = _supplier(db, company.id)
    asset = create_asset(
        db, company_id=company.id, name="أثاث مكتب", cost=D("5000"),
        acquisition_date=date(2026, 12, 1), category="FA_FURNITURE",
        source="supplier", supplier_id=supplier.id, paid_now=D("2000"),
        payment_source="cash", useful_life_years=8,
    )
    db.commit()

    assert D(str(asset.cost)) == D("5000.00")
    assert role_balance(db, company.id, "AP_CONTROL") == D("3000.00")
    assert role_balance(db, company.id, "CASH") == D("-2000.00")


def test_paid_now_cannot_exceed_the_total(db):
    company = _company(db)
    supplier = _supplier(db, company.id)
    with pytest.raises(FixedAssetError) as err:
        create_asset(
            db, company_id=company.id, name="معدة", cost=D("1000"),
            acquisition_date=date(2026, 12, 1), source="supplier",
            supplier_id=supplier.id, paid_now=D("1500"), useful_life_years=3,
        )
    assert "المدفوع الآن" in str(err.value)
    assert db.query(JournalEntry).count() == 0


def test_supplier_from_another_company_is_rejected(db):
    company = _company(db)
    other = _company(db, name="شركة تانية")
    foreign = _supplier(db, other.id, name="مورد برّه")
    with pytest.raises(FixedAssetError) as err:
        create_asset(
            db, company_id=company.id, name="معدة", cost=D("1000"),
            acquisition_date=date(2026, 12, 1), source="supplier",
            supplier_id=foreign.id, useful_life_years=3,
        )
    assert "المورد" in str(err.value)
    assert role_balance(db, company.id, "FA_MACHINERY") == D("0")


def test_vat_included_price_posts_input_vat(db):
    company = _company(db, vat_registered=True)
    supplier = _supplier(db, company.id)
    asset = create_asset(
        db, company_id=company.id, name="سيارة نقل", cost=D("1140"),
        acquisition_date=date(2026, 12, 1), category="FA_VEHICLES",
        source="supplier", supplier_id=supplier.id, paid_now=D("1140"),
        payment_source="bank", useful_life_years=4,
        vat_rate=D("14"), price_includes_vat=True,
    )
    db.commit()

    # 1140 شامل 14% → صافي 1000 وضريبة 140، والتكلفة المسجلة للمعدة = 1000.
    assert D(str(asset.cost)) == D("1000.00")
    assert role_balance(db, company.id, "FA_VEHICLES") == D("1000.00")
    assert role_balance(db, company.id, "VAT_INPUT") == D("140.00")
    assert role_balance(db, company.id, "BANK") == D("-1140.00")


def test_vat_excluded_price_adds_input_vat_on_top(db):
    company = _company(db, vat_registered=True)
    supplier = _supplier(db, company.id)
    create_asset(
        db, company_id=company.id, name="حاسب", cost=D("1000"),
        acquisition_date=date(2026, 12, 1), category="FA_IT",
        source="supplier", supplier_id=supplier.id, useful_life_years=3,
        vat_rate=D("14"), price_includes_vat=False,
    )
    db.commit()
    assert role_balance(db, company.id, "FA_IT") == D("1000.00")
    assert role_balance(db, company.id, "VAT_INPUT") == D("140.00")
    assert role_balance(db, company.id, "AP_CONTROL") == D("1140.00")


def test_vat_rejected_for_unregistered_company(db):
    company = _company(db, vat_registered=False)
    supplier = _supplier(db, company.id)
    with pytest.raises(FixedAssetError) as err:
        create_asset(
            db, company_id=company.id, name="حاسب", cost=D("1000"),
            acquisition_date=date(2026, 12, 1), category="FA_IT",
            source="supplier", supplier_id=supplier.id, useful_life_years=3,
            vat_rate=D("14"),
        )
    assert "غير مسجلة" in str(err.value)
