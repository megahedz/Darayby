"""البند 20-5 — تفعيل/إيقاف المخزون من إعدادات الشركة.

يتحقق من:
  * التفعيل في أي وقت بيشيل «وضع الأصناف» ويسيب بيانات الأصناف زي ما هي.
  * الإيقاف بدون رصيد مسموح.
  * الإيقاف ومعاه رصيد: مرفوض إلا بتأكيد صريح، والتأكيد بيعرض قيمة المخزون
    وما بيمسحش أي حركة أو صنف.
  * رصيد شركة تانية ما يدخلش في الحساب.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.main import update_settings
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.inventory import Product, StockMovement


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


def _company(db, name="شركة المخزون"):
    c = Company(name=name, currency="EGP", inventory_enabled=True)
    db.add(c)
    db.commit()
    return c


def _product(db, company_id, qty="10", cost="500"):
    p = Product(company_id=company_id, name="صنف تجربة", unit="قطعة",
                purchase_price=D(cost), selling_price=D(cost),
                current_stock=D(qty))
    db.add(p)
    db.commit()
    return p


def test_enabling_inventory_clears_catalog_mode(db):
    company = _company(db)
    company.catalog_mode = True
    company.inventory_enabled = False
    db.commit()

    update_settings(company_id=company.id, inventory_enabled=True,
                    membership=None, db=db)
    db.refresh(company)
    assert company.inventory_enabled is True
    assert company.catalog_mode is False


def test_disabling_with_no_stock_is_allowed(db):
    company = _company(db)
    update_settings(company_id=company.id, inventory_enabled=False,
                    membership=None, db=db)
    db.refresh(company)
    assert company.inventory_enabled is False
    assert company.catalog_mode is True


def test_disabling_with_stock_needs_explicit_confirmation(db):
    company = _company(db)
    _product(db, company.id, qty="10", cost="500")   # 5000.00

    with pytest.raises(HTTPException) as err:
        update_settings(company_id=company.id, inventory_enabled=False,
                        membership=None, db=db)
    assert err.value.status_code == 422
    assert "5000.00" in str(err.value.detail)
    db.refresh(company)
    assert company.inventory_enabled is True


def test_confirmed_disable_keeps_stock_data_and_movements(db):
    company = _company(db)
    product = _product(db, company.id, qty="10", cost="500")
    db.add(StockMovement(company_id=company.id, product_id=product.id,
                         movement_date=date(2026, 12, 1),
                         movement_type="in", quantity=D("10"),
                         unit_cost=D("500")))
    db.commit()
    movements = db.query(StockMovement).count()

    update_settings(company_id=company.id, inventory_enabled=False,
                    confirm_inventory_off=True, membership=None, db=db)
    db.refresh(company)
    db.refresh(product)
    assert company.inventory_enabled is False
    assert company.catalog_mode is True
    # مفيش حذف ولا تصفير: الكميات والحركات زي ما هي.
    assert D(str(product.current_stock)) == D("10")
    assert db.query(StockMovement).count() == movements


def test_stock_value_is_isolated_per_company(db):
    company = _company(db)
    other = _company(db, name="شركة تانية")
    _product(db, other.id, qty="100", cost="900")

    # شركة بدون مخزون: الإيقاف يعدي حتى مع مخزون عند شركة تانية.
    update_settings(company_id=company.id, inventory_enabled=False,
                    membership=None, db=db)
    db.refresh(company)
    assert company.inventory_enabled is False
