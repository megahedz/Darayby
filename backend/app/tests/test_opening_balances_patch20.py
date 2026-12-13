"""البند 20-2 — تصحيح الأرصدة الافتتاحية.

يتحقق من:
  * القيد المسجّل يُقرأ برصيده الحقيقي (مش حقول فاضية).
  * «تصحيح» = قيد عكس للقديم + قيد جديد في معاملة واحدة، والسبب في سجل التدقيق.
  * رأس المال التلقائي يتحسب من جديد بعد التصحيح.
  * الرفض في فترة مقفولة، وعزل company_id.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.accounting.erp_reports import role_balance
from app.main import (
    correct_opening_balances, get_opening_balances, post_opening_balances,
)
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.journal import JournalEntry
from app.models.misc import AuditLog
from app.models.operations import FinancialYear


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    from app.accounting.erp_chart import seed_erp_chart
    c = Company(name="شركة التصحيح", currency="EGP")
    db.add(c)
    db.flush()
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _balanced(db, company_id):
    """مجموع المدين = مجموع الدائن على كل قيود الشركة."""
    entries = db.query(JournalEntry).filter(JournalEntry.company_id == company_id).all()
    debit = sum((l.debit for e in entries for l in e.lines), D("0.00"))
    credit = sum((l.credit for e in entries for l in e.lines), D("0.00"))
    return debit == credit


def test_posted_balances_are_readable_from_the_entry(db, company):
    post_opening_balances(
        company_id=company.id, cash=D("10000"), customers=D("3000"),
        suppliers=D("1000"), capital_auto=True,
        entry_date=date(2026, 12, 1), record=None, db=db,
    )
    balances = get_opening_balances(company.id, db)["balances"]
    assert D(balances["cash"]) == D("10000.00")
    assert D(balances["customers"]) == D("3000.00")
    assert D(balances["suppliers"]) == D("1000.00")
    assert D(balances["capital"]) == D("12000.00")


def test_correction_reverses_and_posts_a_new_entry(db, company):
    first = post_opening_balances(
        company_id=company.id, cash=D("10000"), capital_auto=True,
        entry_date=date(2026, 12, 1), record=None, db=db,
    )
    res = correct_opening_balances(
        company_id=company.id, reason="خطأ في رصيد الخزينة",
        cash=D("12000"), capital_auto=True,
        entry_date=date(2026, 12, 2), record=None, db=db,
    )

    assert res["reversed_entry_ids"] == [first["journal_entry_id"]]
    assert res["owner_capital"] == "12000.00"
    # القديم (10000) + العكس (−10000) + الجديد (12000) = 12000 على الخزينة.
    assert role_balance(db, company.id, "CASH") == D("12000.00")
    assert role_balance(db, company.id, "OWNER_CAPITAL") == D("12000.00")
    assert _balanced(db, company.id)

    # القيد الجديد هو الساري، والقديم ملغى بقيد عكس.
    entries = db.query(JournalEntry).filter(
        JournalEntry.company_id == company.id).all()
    types = sorted(e.reference_type for e in entries)
    assert types == ["opening_balance", "opening_balance", "reversal_of_opening_balance"]

    status = get_opening_balances(company.id, db)
    assert status["posted"] is True
    assert status["journal_entry_id"] == res["journal_entry_id"]
    assert D(status["balances"]["cash"]) == D("12000.00")

    audit = db.query(AuditLog).filter(
        AuditLog.action == "correct_opening_balance").one()
    assert "خطأ في رصيد الخزينة" in audit.new_value


def test_second_correction_only_reverses_the_live_entry(db, company):
    post_opening_balances(company_id=company.id, cash=D("1000"), capital_auto=True,
                          entry_date=date(2026, 12, 1), record=None, db=db)
    first = correct_opening_balances(
        company_id=company.id, reason="تصحيح أول", cash=D("2000"),
        capital_auto=True, entry_date=date(2026, 12, 2), record=None, db=db)
    second = correct_opening_balances(
        company_id=company.id, reason="تصحيح ثاني", cash=D("3000"),
        capital_auto=True, entry_date=date(2026, 12, 3), record=None, db=db)

    assert second["reversed_entry_ids"] == [first["journal_entry_id"]]
    assert role_balance(db, company.id, "CASH") == D("3000.00")
    assert role_balance(db, company.id, "OWNER_CAPITAL") == D("3000.00")
    assert _balanced(db, company.id)


def test_correction_requires_a_reason(db, company):
    post_opening_balances(company_id=company.id, cash=D("1000"), capital_auto=True,
                          entry_date=date(2026, 12, 1), record=None, db=db)
    with pytest.raises(HTTPException) as err:
        correct_opening_balances(
            company_id=company.id, reason="  ", cash=D("2000"),
            capital_auto=True, entry_date=date(2026, 12, 2), record=None, db=db)
    assert err.value.status_code == 400
    assert "سبب" in err.value.detail
    assert db.query(JournalEntry).count() == 1


def test_correction_is_rejected_in_a_closed_period(db, company):
    post_opening_balances(company_id=company.id, cash=D("1000"), capital_auto=True,
                          entry_date=date(2026, 12, 1), record=None, db=db)
    db.add(FinancialYear(
        company_id=company.id, name="2026",
        start_date=date(2026, 1, 1), end_date=date(2026, 12, 31), is_closed=True,
    ))
    db.commit()
    before = db.query(JournalEntry).count()
    with pytest.raises(HTTPException) as err:
        correct_opening_balances(
            company_id=company.id, reason="تصحيح", cash=D("2000"),
            capital_auto=True, entry_date=date(2026, 6, 1), record=None, db=db)
    assert err.value.status_code == 400
    assert "مقفولة" in err.value.detail
    # مفيش أي قيد اتعمل ولا اتلغي.
    assert db.query(JournalEntry).count() == before
    assert role_balance(db, company.id, "CASH") == D("1000.00")


def test_correction_is_isolated_per_company(db, company):
    from app.accounting.erp_chart import seed_erp_chart
    other = Company(name="شركة تانية", currency="EGP")
    db.add(other)
    db.flush()
    seed_erp_chart(db, other.id)
    db.commit()

    post_opening_balances(company_id=company.id, cash=D("1000"), capital_auto=True,
                          entry_date=date(2026, 12, 1), record=None, db=db)
    with pytest.raises(HTTPException) as err:
        correct_opening_balances(
            company_id=other.id, reason="تصحيح", cash=D("5000"),
            capital_auto=True, entry_date=date(2026, 12, 2), record=None, db=db)
    assert err.value.status_code == 404
    assert role_balance(db, company.id, "CASH") == D("1000.00")
    assert db.query(JournalEntry).filter(
        JournalEntry.company_id == other.id).count() == 0
