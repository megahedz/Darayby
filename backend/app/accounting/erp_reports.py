"""
Ledger reports for the ERP chart — all read from journal_entry_lines only, and
all identify accounts by role so a renamed or moved account still reports
correctly.

Sign convention per account type (not per account), so contra accounts net out
by themselves: assets/COGS/expenses are debit-positive, liabilities/equity/
revenue are credit-positive. A sales-returns line (credit-nature revenue with
a debit balance) therefore reduces revenue, and accumulated depreciation
reduces assets — exactly as the balance sheet should show them.
"""
from __future__ import annotations

from datetime import date
from decimal import Decimal
from typing import Optional

from sqlalchemy import and_, func
from sqlalchemy.orm import Session

from app.models.accounts import Account, AccountType
from app.models.journal import JournalEntry, JournalEntryLine
from app.accounting.erp_chart import account_by_role

ZERO = Decimal("0.00")
DEBIT_POSITIVE_TYPES = {"ASSET", "COGS", "EXPENSE"}


def _signed(account_type: str, debit: Decimal, credit: Decimal) -> Decimal:
    return debit - credit if account_type in DEBIT_POSITIVE_TYPES else credit - debit


def account_totals(db: Session, company_id: int, as_of: Optional[date] = None) -> list[dict]:
    q = (
        db.query(
            Account.id, Account.code, Account.name_ar, Account.normal_balance,
            Account.is_contra, Account.statement, AccountType.code,
            func.coalesce(func.sum(JournalEntryLine.debit), 0),
            func.coalesce(func.sum(JournalEntryLine.credit), 0),
        )
        .join(AccountType, Account.account_type_id == AccountType.id)
        .outerjoin(JournalEntryLine, JournalEntryLine.account_id == Account.id)
        .outerjoin(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .filter(Account.company_id == company_id)
    )
    if as_of is not None:
        q = q.filter((JournalEntry.entry_date <= as_of) | (JournalEntry.id.is_(None)))
    q = q.group_by(Account.id, Account.code, Account.name_ar, Account.normal_balance,
                   Account.is_contra, Account.statement, AccountType.code)

    rows = []
    for account_id, code, name_ar, normal_balance, is_contra, statement, type_code, debit, credit in q.all():
        debit, credit = Decimal(debit or 0), Decimal(credit or 0)
        rows.append({
            "account_id": account_id, "code": code, "name_ar": name_ar,
            "account_type": type_code, "normal_balance": normal_balance,
            "is_contra": bool(is_contra), "statement": statement,
            "debit": debit, "credit": credit,
            "balance": _signed(type_code, debit, credit),
        })
    return rows


def _net_type(rows: list[dict], type_code: str) -> Decimal:
    return sum((r["balance"] for r in rows if r["account_type"] == type_code), ZERO)


def trial_balance(db: Session, company_id: int, as_of: Optional[date] = None) -> dict:
    rows = [r for r in account_totals(db, company_id, as_of) if r["debit"] or r["credit"]]
    total_debit = sum((r["debit"] for r in rows), ZERO)
    total_credit = sum((r["credit"] for r in rows), ZERO)
    return {
        "rows": rows, "total_debit": total_debit, "total_credit": total_credit,
        "is_balanced": total_debit == total_credit,
    }


def profit_and_loss(db: Session, company_id: int, as_of: Optional[date] = None) -> dict:
    rows = account_totals(db, company_id, as_of)
    revenue = _net_type(rows, "REVENUE")
    cogs = _net_type(rows, "COGS")
    expenses = _net_type(rows, "EXPENSE")
    return {
        "revenue": revenue, "cogs": cogs, "gross_profit": revenue - cogs,
        "expenses": expenses, "net_profit": revenue - cogs - expenses,
    }


def balance_sheet(db: Session, company_id: int, as_of: Optional[date] = None) -> dict:
    """Assets = Liabilities + Equity, where equity always carries the
    current-year result (rule 3)."""
    rows = account_totals(db, company_id, as_of)
    assets = _net_type(rows, "ASSET")
    liabilities = _net_type(rows, "LIABILITY")
    equity_accounts = _net_type(rows, "EQUITY")
    net_profit = profit_and_loss(db, company_id, as_of)["net_profit"]
    equity = equity_accounts + net_profit
    return {
        "assets": assets, "liabilities": liabilities,
        "equity_accounts": equity_accounts, "current_year_result": net_profit,
        "equity": equity, "liabilities_plus_equity": liabilities + equity,
        "is_balanced": assets == (liabilities + equity),
    }


def _role_movement(db: Session, company_id: int, role: str,
                   start: Optional[date] = None, end: Optional[date] = None) -> tuple[Decimal, Decimal]:
    account = account_by_role(db, company_id, role)
    q = (
        db.query(JournalEntryLine, JournalEntry)
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .filter(JournalEntryLine.account_id == account.id, JournalEntry.company_id == company_id)
    )
    if start is not None:
        q = q.filter(JournalEntry.entry_date >= start)
    if end is not None:
        q = q.filter(JournalEntry.entry_date <= end)
    debit, credit = q.with_entities(
        func.coalesce(func.sum(JournalEntryLine.debit), 0),
        func.coalesce(func.sum(JournalEntryLine.credit), 0),
    ).one()
    return Decimal(debit or 0), Decimal(credit or 0)


def role_balance(db: Session, company_id: int, role: str, as_of: Optional[date] = None) -> Decimal:
    """Signed balance in the account's own normal-balance direction."""
    account = account_by_role(db, company_id, role)
    debit, credit = _role_movement(db, company_id, role, end=as_of)
    normal = account.normal_balance or ("D" if account.account_type.nature.value == "debit" else "C")
    return (debit - credit) if normal == "D" else (credit - debit)


def vat_summary(db: Session, company_id: int, start: Optional[date] = None,
                end: Optional[date] = None) -> dict:
    out_debit, out_credit = _role_movement(db, company_id, "VAT_OUTPUT", start, end)
    in_debit, in_credit = _role_movement(db, company_id, "VAT_INPUT", start, end)
    output = out_credit - out_debit
    inp = in_debit - in_credit
    return {
        "output_vat": output, "input_vat": inp,
        "net_vat_due": output - inp,
        "vat_payable_balance": role_balance(db, company_id, "VAT_PAYABLE"),
        "credit_forward_balance": role_balance(db, company_id, "VAT_CREDIT_FORWARD"),
    }


def wht_summary(db: Session, company_id: int, start: Optional[date] = None,
                end: Optional[date] = None) -> dict:
    r_debit, r_credit = _role_movement(db, company_id, "WHT_RECEIVABLE", start, end)
    p_debit, p_credit = _role_movement(db, company_id, "WHT_PAYABLE", start, end)
    return {
        "withheld_by_customers": r_debit - r_credit,
        "withheld_from_suppliers": p_credit - p_debit,
        "receivable_balance": role_balance(db, company_id, "WHT_RECEIVABLE"),
        "payable_balance": role_balance(db, company_id, "WHT_PAYABLE"),
    }


def tax_adjustment(db: Session, company_id: int, as_of: Optional[date] = None) -> dict:
    """Tax-sensitive expense accounts by their `tax_deductible` default
    (Y/N/C). A default only — the tax specialist edits it per company."""
    rows = [
        r for r in account_totals(db, company_id, as_of)
        if r["statement"] == "PL" and r["account_type"] in ("EXPENSE", "COGS") and r["balance"]
    ]
    accounts = {
        a.code: a for a in db.query(Account).filter(Account.company_id == company_id).all()
    }
    buckets = {"Y": [], "N": [], "C": []}
    for r in rows:
        flag = (accounts[r["code"]].tax_deductible or "").upper()
        if flag in buckets:
            buckets[flag].append({"code": r["code"], "name_ar": r["name_ar"], "amount": r["balance"]})
    return {
        "deductible": buckets["Y"], "non_deductible": buckets["N"], "needs_review": buckets["C"],
        "deductible_total": sum((x["amount"] for x in buckets["Y"]), ZERO),
        "non_deductible_total": sum((x["amount"] for x in buckets["N"]), ZERO),
        "review_total": sum((x["amount"] for x in buckets["C"]), ZERO),
    }
