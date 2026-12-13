"""البند 20-6 — بطاقة صافي الربح في الرئيسية.

يتحقق من:
  * تكلفة المبيعات = مشتريات الفترة، وصافي الربح =
    المبيعات − المشتريات − المصروفات (برنامج حسابات بدون نظام تكاليف).
  * مبيعات 10,000 وشراء مخزون 2,000 = ربح 8,000 حتى لو الصنف تكلفته صفر.
  * صنف اتباع وتكلفته صفر بيظهر في «أصناف_بدون_تكلفة».
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from sqlalchemy.orm import Session

from app.accounting.dashboard_stats import inventory_purchases
from app.accounting.erp_chart import seed_erp_chart
from app.accounting.reports import profit_and_loss
from app.accounting.transactions import record_purchase, record_sale
from app.main import dashboard
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.inventory import Product


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    from app.accounting.chart_of_accounts import seed_chart_of_accounts

    c = Company(name="شركة الربح", currency="EGP", inventory_enabled=True)
    db.add(c)
    db.flush()
    seed_chart_of_accounts(db, c.id)
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _product(db, company_id, name, cost):
    p = Product(company_id=company_id, name=name, unit="قطعة",
                purchase_price=D(cost), selling_price=D(cost),
                current_stock=D("0"))
    db.add(p)
    db.commit()
    return p


def test_sold_inventory_purchase_is_not_double_counted(db, company):
    product = _product(db, company.id, "محرك مياه", "2000")
    today = date.today()
    record_purchase(
        db, company_id=company.id, entry_date=today, amount=D("2000"),
        is_credit=False, method="cash", goes_to_inventory=True,
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "2000"}],
    )
    record_sale(
        db, company_id=company.id, entry_date=today, amount=D("10000"),
        is_credit=False, method="cash",
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "10000"}],
    )
    db.commit()

    pl = profit_and_loss(db, company.id, start=today.replace(day=1), end=today)
    assert pl["revenue"] == D("10000.00")
    assert pl["cogs"] == D("2000.00")
    assert pl["net_profit"] == D("8000.00")

    data = dashboard(company.id, start=today.replace(day=1), db=db)
    assert data["صافي_الربح"] == "8000.00"
    assert data["تكلفة_المبيعات"] == "2000.00"
    assert data["مبيعات_الفترة"] == "10000.00"
    # المخزون اللي اتباع بالكامل: مفيش مشتريات عالقة.
    assert data["مشتريات_المخزون"] == "0.00"
    assert data["أصناف_بدون_تكلفة"] == []


def test_unsold_inventory_is_reported_separately(db, company):
    product = _product(db, company.id, "محرك تاني", "2000")
    today = date.today()
    record_purchase(
        db, company_id=company.id, entry_date=today, amount=D("2000"),
        is_credit=False, method="cash", goes_to_inventory=True,
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "2000"}],
    )
    db.commit()

    data = dashboard(company.id, start=today.replace(day=1), db=db)
    assert data["مشتريات_المخزون"] == "2000.00"
    # البضاعة اللي في المخزون مشتريات، فبتتخصم من الربح.
    assert data["تكلفة_المبيعات"] == "2000.00"
    assert data["صافي_الربح"] == "-2000.00"
    assert inventory_purchases(db, company.id, today.replace(day=1)) == D("2000.00")


def test_accounting_only_card_uses_purchases_as_cost(db, company):
    """السيناريو اللي المستخدم بلّغ عنه: شراء 2,000 بدون بنود أصناف
    وبيعة 10,000 لصنف تكلفته صفر — الربح لازم 8,000 مش 10,000."""
    product = _product(db, company.id, "صنف بدون تكلفة", "0")
    today = date.today()
    record_purchase(
        db, company_id=company.id, entry_date=today, amount=D("2000"),
        is_credit=False, method="cash", goes_to_inventory=True,
    )
    record_sale(
        db, company_id=company.id, entry_date=today, amount=D("10000"),
        is_credit=False, method="cash",
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "10000"}],
    )
    db.commit()

    data = dashboard(company.id, start=today.replace(day=1), db=db)
    assert data["مبيعات_الفترة"] == "10000.00"
    assert data["تكلفة_المبيعات"] == "2000.00"
    assert data["المصروفات"] == "0.00"
    assert data["صافي_الربح"] == "8000.00"


def test_item_sold_with_zero_cost_is_flagged(db, company):
    product = _product(db, company.id, "صنف بدون تكلفة", "0")
    today = date.today()
    record_sale(
        db, company_id=company.id, entry_date=today, amount=D("500"),
        is_credit=False, method="cash",
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "500"}],
    )
    db.commit()

    data = dashboard(company.id, start=today.replace(day=1), db=db)
    assert D(data["تكلفة_المبيعات"]) == D("0")
    assert data["صافي_الربح"] == "500.00"
    names = [r["name"] for r in data["أصناف_بدون_تكلفة"]]
    assert names == ["صنف بدون تكلفة"]
    assert data["أصناف_بدون_تكلفة"][0]["id"] == product.id
