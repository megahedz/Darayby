"""إيقاف المخزون بيخفي الكميات والتقارير — والقيود ما بتتأثرش.

يتحقق من:
  * بعد الإيقاف: تقرير المخزون وحركات المخزون والمطابقة والجرد كلهم مرفوضين
    برسالة واضحة.
  * الرئيسية ما ترجّعش أصناف تحت الحد ولا مشتريات مخزون.
  * القيود وبنودها وأرصدة الأستاذ زي ما هي قبل وبعد الإيقاف.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.accounting.chart_of_accounts import seed_chart_of_accounts
from app.accounting.erp_chart import seed_erp_chart
from app.accounting.erp_reports import role_balance
from app.accounting.transactions import record_purchase
from app.main import (
    dashboard, post_stocktake, report_inventory, report_stock_movements,
    stock_reconciliation, update_settings,
)
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.inventory import Product
from app.models.journal import JournalEntry, JournalEntryLine


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    c = Company(name="شركة إخفاء المخزون", currency="EGP", inventory_enabled=True)
    db.add(c)
    db.flush()
    seed_chart_of_accounts(db, c.id)
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _with_stock(db, company):
    product = Product(company_id=company.id, name="محرك مياه", unit="قطعة",
                      purchase_price=D("2000"), selling_price=D("3000"),
                      current_stock=D("0"), minimum_stock=D("2"))
    db.add(product)
    db.commit()
    record_purchase(
        db, company_id=company.id, entry_date=date.today(), amount=D("2000"),
        is_credit=False, method="cash", goes_to_inventory=True,
        items=[{"product_id": product.id, "quantity": 1, "unit_price": "2000"}],
    )
    db.commit()
    return product


def _journal_state(db, company_id):
    entries = db.query(JournalEntry).filter(
        JournalEntry.company_id == company_id).order_by(JournalEntry.id).all()
    lines = db.query(JournalEntryLine).filter(
        JournalEntryLine.journal_entry_id.in_([e.id for e in entries] or [-1])).all()
    return (
        [(e.id, e.reference_type, str(e.entry_date)) for e in entries],
        [(l.account_id, str(l.debit), str(l.credit)) for l in lines],
    )


def test_inventory_reports_are_refused_after_disabling(db, company):
    _with_stock(db, company)
    # والمخزون شغّال التقارير بترجع بيانات.
    assert report_inventory(company.id, db)["rows"]

    update_settings(company_id=company.id, inventory_enabled=False,
                    confirm_inventory_off=True, membership=None, db=db)
    db.commit()

    for call in (
        lambda: report_inventory(company.id, db),
        lambda: report_stock_movements(company.id, db=db),
        lambda: stock_reconciliation(company.id, db=db),
        lambda: post_stocktake(company.id, items_json='[{"product_id": 1, "counted_qty": 5}]',
                               record=None, db=db),
    ):
        with pytest.raises(HTTPException) as err:
            call()
        assert err.value.status_code == 400
        assert "المخزون متوقف" in str(err.value.detail)


def test_dashboard_hides_stock_quantities_after_disabling(db, company):
    _with_stock(db, company)
    data = dashboard(company.id, db=db)
    # الكمية 1 والحد الأدنى 2 → تنبيه واحد والمخزون شغّال.
    assert data["أصناف_تحت_الحد"]["count"] == 1

    update_settings(company_id=company.id, inventory_enabled=False,
                    confirm_inventory_off=True, membership=None, db=db)
    db.commit()

    data = dashboard(company.id, db=db)
    assert data["أصناف_تحت_الحد"] == {"count": 0, "items": []}
    assert data["مشتريات_المخزون"] == "0.00"


def test_journal_entries_are_untouched_by_disabling(db, company):
    _with_stock(db, company)
    before = _journal_state(db, company.id)
    inv_before = role_balance(db, company.id, "INVENTORY")

    update_settings(company_id=company.id, inventory_enabled=False,
                    confirm_inventory_off=True, membership=None, db=db)
    db.commit()

    after = _journal_state(db, company.id)
    assert after == before
    assert role_balance(db, company.id, "INVENTORY") == inv_before
