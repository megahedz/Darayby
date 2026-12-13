import pytest
from decimal import Decimal as D
from datetime import date

from app.accounting.transactions import record_sale
from app.main import dashboard
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.inventory import Product
from app.cache import clear_all, company_version


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    clear_all()
    session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    from app.accounting.chart_of_accounts import seed_chart_of_accounts
    from app.accounting.erp_chart import seed_erp_chart
    c = Company(name="شركة كاش", currency="EGP", inventory_enabled=True)
    db.add(c)
    db.flush()
    seed_chart_of_accounts(db, c.id)
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _product(db, company_id, name="صنف", cost="0"):
    p = Product(company_id=company_id, name=name, unit="قطعة",
                purchase_price=D(cost), selling_price=D(cost),
                current_stock=D("0"))
    db.add(p)
    db.commit()
    return p


def test_dashboard_cache_invalidates_after_sale(db, company):
    today = date.today()
    ms = today.replace(day=1)
    # prime cache
    first = dashboard(company.id, start=ms, db=db)
    assert D(first["مبيعات_الفترة"]) == D("0")

    product = _product(db, company.id, "صنف", "0")
    record_sale(db, company_id=company.id, entry_date=today, amount=D("500"),
                is_credit=False, method="cash",
                items=[{"product_id": product.id, "quantity": 1, "unit_price": "500"}])
    db.commit()

    second = dashboard(company.id, start=ms, db=db)
    assert D(second["مبيعات_الفترة"]) == D("500.00")


def test_dashboard_cache_isolated_by_company(db):
    from app.accounting.chart_of_accounts import seed_chart_of_accounts
    from app.accounting.erp_chart import seed_erp_chart
    c2 = Company(name="شركة ثانية", currency="EGP", inventory_enabled=True)
    db.add(c2)
    db.flush()
    seed_chart_of_accounts(db, c2.id)
    seed_erp_chart(db, c2.id)
    db.commit()

    today = date.today()
    ms = today.replace(day=1)
    # prime both
    d1 = dashboard(1 if False else c2.id, start=ms, db=db)
    # ensure no cross: company 1 (if exists) not created; just check version isolation
    v_before = company_version(c2.id)
    # bump company 1 (non-existent version) should not change c2 version
    from app.cache import bump_company
    bump_company(999999)
    assert company_version(c2.id) == v_before
