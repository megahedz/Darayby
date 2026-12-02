"""List API for the ERP chart + the one opening-balances entry.

The UI screens (شجرة الحسابات / رأس المال والأرصدة الافتتاحية) read/write through
these two endpoints, so they are exercised directly against a seeded company.
"""
from datetime import date
from decimal import Decimal

import pytest
from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.main import list_accounts, post_opening_balances
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.journal import JournalEntry
from app.accounting.erp_chart import seed_erp_chart


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    c = Company(name="شركة واجهة الحسابات", currency="EGP")
    db.add(c)
    db.flush()
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def test_list_accounts_returns_the_whole_tree_with_roles(db, company):
    rows = list_accounts(company.id, db)
    assert len(rows) == 202
    by_code = {r["code"]: r for r in rows}
    cash = by_code["111010"]
    assert cash["system_role"] == "CASH"
    assert cash["is_postable"] is True
    header = by_code["100000"]
    assert header["is_postable"] is False  # حساب رئيسي لا يقبل القيود
    ar = by_code["113010"]
    assert ar["subledger"] == "CUSTOMER"
    assert ar["parent_code"] == "113000"
    assert "balance" in ar


def test_opening_balance_is_posted_once_and_must_balance(db, company):
    entry = post_opening_balances(
        company_id=company.id,
        cash=Decimal("5000"),
        bank=Decimal("1000"),
        customers=Decimal("2000"),
        suppliers=Decimal("1000"),
        capital=Decimal("7000"),
        entry_date=date(2026, 12, 1),
        record=None,
        db=db,
    )
    assert entry["total"] == "8000.00"
    saved = db.query(JournalEntry).filter(
        JournalEntry.company_id == company.id,
        JournalEntry.reference_type == "opening_balance",
    ).all()
    assert len(saved) == 1
    debit = sum((l.debit for l in saved[0].lines), Decimal("0"))
    credit = sum((l.credit for l in saved[0].lines), Decimal("0"))
    assert debit == credit == Decimal("8000.00")

    # لا يُعاد الترحيل: القيد الثاني مرفوض
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, cash=Decimal("1"), capital=Decimal("1"),
            entry_date=date(2026, 12, 2), record=None, db=db,
        )
    assert err.value.status_code == 400


def test_unbalanced_opening_balances_are_rejected(db, company):
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, cash=Decimal("5000"), capital=Decimal("4000"),
            entry_date=date(2026, 12, 1), record=None, db=db,
        )
    assert err.value.status_code == 400
    assert db.query(JournalEntry).count() == 0


def test_fixed_assets_need_an_account(db, company):
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, fixed_assets=Decimal("5000"),
            capital=Decimal("5000"), entry_date=date(2026, 12, 1),
            record=None, db=db,
        )
    assert err.value.status_code == 400
