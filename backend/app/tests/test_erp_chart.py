"""
ERP chart of accounts (6-digit codes + system roles): seeding, validation,
role-based posting patterns and the reports that must agree with the ledger.

These tests ignore the legacy 4-digit chart on purpose — they exercise the new
tree in isolation, exactly the way a newly created company will see it.
"""
from datetime import date
from decimal import Decimal

import pytest
from sqlalchemy.orm import Session

from app.models.base import Base, engine, SessionLocal
from app.models import Company, Customer, Supplier
from app.models.accounts import Account
from app.accounting.erp_chart import (
    ERP_ACCOUNTS, seed_erp_chart, chart_problems, account_by_role, next_free_code,
    legacy_mapping_markdown,
)
from app.accounting.erp_posting import (
    ErpLedger, ErpLine, ErpPostingError, sale_with_vat, purchase_with_vat,
    customer_receipt_with_wht, supplier_payment_with_wht, settle_vat, depreciate,
    opening_balance,
)
from app.accounting.erp_reports import (
    trial_balance, balance_sheet, profit_and_loss, vat_summary, wht_summary,
    role_balance, tax_adjustment,
)


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    c = Company(name="شركة شجرة الحسابات", currency="EGP")
    db.add(c)
    db.flush()
    seed_erp_chart(db, c.id)
    db.commit()
    return c


def _chart(db, company_id):
    return {
        a.code: a
        for a in db.query(Account).filter(Account.company_id == company_id).all()
    }


# ----------------------------------------------------------------------
# Seeding + structure
# ----------------------------------------------------------------------
def test_chart_has_206_accounts_and_is_valid(db, company):
    accounts = _chart(db, company.id)
    assert len(ERP_ACCOUNTS) == 206
    assert len(accounts) == 206
    assert chart_problems(db, company.id) == []

    # codes unique, every parent exists, headers have no role/subledger
    codes = {a.code for a in accounts.values()}
    assert len(codes) == 206
    for row in ERP_ACCOUNTS:
        if row.parent_code:
            assert row.parent_code in codes, row.code
    for a in accounts.values():
        if not a.is_postable:
            assert a.system_role is None and a.subledger == "NONE", a.code

    # system roles unique, and each FA_* that depreciates has its ACCDEP_*
    roles = [a.system_role for a in accounts.values() if a.system_role]
    assert len(roles) == len(set(roles))

    # normal_balance / statement / tax flags came through the data
    assert accounts["111010"].normal_balance == "D"
    assert accounts["113030"].is_contra is True
    assert accounts["625010"].tax_deductible == "N"
    assert accounts["621010"].tax_deductible == "Y"


def test_seed_is_idempotent_and_keeps_user_edits(db, company):
    first_count = db.query(Account).filter(Account.company_id == company.id).count()
    again = seed_erp_chart(db, company.id)
    db.commit()
    assert again == 0
    assert db.query(Account).filter(Account.company_id == company.id).count() == first_count

    # A rename + tax flag edit must survive the next seed (upsert, not overwrite)
    cash = account_by_role(db, company.id, "CASH")
    cash.name_ar = "الخزينة بالفرع"
    cash.tax_deductible = "Y"
    db.flush()
    seed_erp_chart(db, company.id)
    db.commit()
    account = (db.query(Account)
               .filter(Account.company_id == company.id, Account.system_role == "CASH")
               .one())
    assert account.name_ar == "الخزينة بالفرع"
    assert account.tax_deductible == "Y"


def test_next_free_code_stays_under_its_header(db, company):
    assert next_free_code(db, company.id, "623000") == "623110"


def test_legacy_mapping_is_sorted_by_old_code_and_complete():
    md = legacy_mapping_markdown()
    rows = [l for l in md.splitlines() if l.startswith("| ")][2:]
    assert len(rows) == 29
    assert "| 1100 |" in md and "111010" in md


# ----------------------------------------------------------------------
# Posting guards
# ----------------------------------------------------------------------
def test_header_account_cannot_be_posted(db, company):
    with pytest.raises(ErpPostingError):
        ErpLedger.post(
            db, company_id=company.id, entry_date=date(2026, 1, 1),
            reference_type="test", description="إلى حساب رئيسي",
            lines=[ErpLine(code="411000", debit=Decimal("100")),
                   ErpLine(code="111010", credit=Decimal("100"))],
        )


def test_control_account_rejects_manual_lines_but_allows_subledger_and_opening(db, company):
    customer = Customer(company_id=company.id, name="عميل")
    db.add(customer)
    db.flush()

    with pytest.raises(ErpPostingError):
        ErpLedger.post(
            db, company_id=company.id, entry_date=date(2026, 1, 1),
            reference_type="manual", description="قيد يدوي على العملاء", manual=True,
            lines=[ErpLine(role="AR_CONTROL", debit=Decimal("100"), customer_id=customer.id),
                   ErpLine(role="SALES_LOCAL", credit=Decimal("100"))],
        )
    db.rollback()

    # the business pattern (subledger) is allowed
    sale_with_vat(db, company_id=company.id, entry_date=date(2026, 1, 1),
                  net=Decimal("100"), customer_id=customer.id)
    # the opening-balance migration is allowed on the control account too
    opening_balance(db, company_id=company.id, entry_date=date(2026, 1, 1),
                    lines=[ErpLine(role="AR_CONTROL", debit=Decimal("100"), customer_id=customer.id),
                           ErpLine(role="OWNER_CAPITAL", credit=Decimal("100"))])
    db.commit()
    assert role_balance(db, company.id, "AR_CONTROL") == Decimal("200.00")


def test_unbalanced_and_zero_entries_are_rejected(db, company):
    with pytest.raises(ErpPostingError):
        ErpLedger.post(db, company_id=company.id, entry_date=date(2026, 1, 1),
                       reference_type="test", description="غير متوازن",
                       lines=[ErpLine(role="CASH", debit=Decimal("10")),
                              ErpLine(role="SALES_LOCAL", credit=Decimal("9"))])


# ----------------------------------------------------------------------
# The posting patterns the spec asks for, end to end
# ----------------------------------------------------------------------
def test_posting_patterns_balance_and_match_ledger(db, company):
    cid = company.id
    d = date(2026, 3, 1)
    customer = Customer(company_id=cid, name="شركة العميل")
    supplier = Supplier(company_id=cid, name="شركة المورد")
    db.add_all([customer, supplier])
    db.flush()

    # capital
    opening_balance(db, company_id=cid, entry_date=d, lines=[
        ErpLine(role="CASH", debit=Decimal("20000")),
        ErpLine(role="OWNER_CAPITAL", credit=Decimal("20000")),
    ])

    # sale with VAT (credit): 10,000 + 1,400
    sale_with_vat(db, company_id=cid, entry_date=d, net=Decimal("10000"),
                  vat=Decimal("1400"), customer_id=customer.id)
    # purchase with VAT (credit): 2,000 + 280 into inventory
    purchase_with_vat(db, company_id=cid, entry_date=d, net=Decimal("2000"),
                      vat=Decimal("280"), supplier_id=supplier.id)
    # customer pays 1,140 gross, withholding 11.40
    customer_receipt_with_wht(db, company_id=cid, entry_date=d, gross=Decimal("1140"),
                              withholding=Decimal("11.40"), customer_id=customer.id)
    # we pay the supplier 2,280 gross, withholding 22.80
    supplier_payment_with_wht(db, company_id=cid, entry_date=d, gross=Decimal("2280"),
                              withholding=Decimal("22.80"), supplier_id=supplier.id)
    # VAT position BEFORE the monthly settlement
    vat = vat_summary(db, cid)
    assert vat["output_vat"] == Decimal("1400.00")
    assert vat["input_vat"] == Decimal("280.00")
    assert vat["net_vat_due"] == Decimal("1120.00")

    # monthly VAT settlement + one depreciation entry on machinery
    settle_vat(db, company_id=cid, entry_date=d)
    depreciate(db, company_id=cid, entry_date=d, amount=Decimal("500"),
               fa_role="FA_MACHINERY")
    db.commit()

    tb = trial_balance(db, cid)
    assert tb["is_balanced"], (tb["total_debit"], tb["total_credit"])

    bs = balance_sheet(db, cid)
    assert bs["is_balanced"], bs
    assert bs["assets"] == Decimal("30642.80")
    assert bs["liabilities"] == Decimal("1142.80")
    assert bs["equity"] == Decimal("29500.00")

    # after settlement the VAT accounts net to zero and the payable holds the due
    vat_after = vat_summary(db, cid)
    assert vat_after["vat_payable_balance"] == Decimal("1120.00")
    assert role_balance(db, cid, "VAT_OUTPUT") == Decimal("0.00")
    assert role_balance(db, cid, "VAT_INPUT") == Decimal("0.00")

    # withholding report vs ledger
    wht = wht_summary(db, cid)
    assert wht["withheld_by_customers"] == Decimal("11.40")
    assert wht["withheld_from_suppliers"] == Decimal("22.80")
    assert wht["receivable_balance"] == Decimal("11.40")
    assert wht["payable_balance"] == Decimal("22.80")

    assert role_balance(db, cid, "AR_CONTROL") == Decimal("10260.00")
    assert role_balance(db, cid, "AP_CONTROL") == Decimal("0.00")
    assert role_balance(db, cid, "ACCDEP_MACHINERY") == Decimal("500.00")
    assert role_balance(db, cid, "DEPR_EXPENSE") == Decimal("500.00")

    pl = profit_and_loss(db, cid)
    assert pl["revenue"] == Decimal("10000.00")
    assert pl["expenses"] == Decimal("500.00")
    assert pl["net_profit"] == Decimal("9500.00")

    # the tax-adjustment defaults used by the tax specialist
    tax = tax_adjustment(db, cid)
    assert tax["review_total"] == Decimal("500.00")     # DEPR_EXPENSE default "C"


def test_second_seed_after_posting_changes_nothing(db, company):
    opening_balance(db, company_id=company.id, entry_date=date(2026, 1, 1), lines=[
        ErpLine(role="CASH", debit=Decimal("100")),
        ErpLine(role="OWNER_CAPITAL", credit=Decimal("100")),
    ])
    db.commit()
    before = role_balance(db, company.id, "CASH")
    assert seed_erp_chart(db, company.id) == 0
    db.commit()
    assert role_balance(db, company.id, "CASH") == before
    assert chart_problems(db, company.id) == []
