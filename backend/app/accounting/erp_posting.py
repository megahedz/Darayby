"""
Role-based posting on the ERP chart (see app/accounting/erp_chart.py).

Every posting pattern here asks for an account by `system_role`, so renaming
an account or moving it in the tree never breaks the engine. Nothing in this
module knows a code.

Guards implemented here (chart rules 1 + 2):
  * header accounts (`is_postable = 0`) can never take a journal line;
  * control accounts (`allow_manual_posting = 0`: customers, suppliers,
    fixed-asset register) reject MANUAL lines; the built-in business patterns
    pass `manual=False` because they are the subledger itself;
  * the only manual posting allowed on a control account is the opening
    balance migration (`reference_type="opening_balance"`);
  * Dr must equal Cr, and no zero-amount entry.
"""
from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import date
from decimal import Decimal, ROUND_HALF_UP
from typing import Optional

from sqlalchemy.orm import Session

from app.models.accounts import Account
from app.models.journal import JournalEntry, JournalEntryLine
from app.models.operations import CashTransaction, BankTransaction
from app.accounting.erp_chart import account_by_role

logger = logging.getLogger(__name__)

TWOPLACES = Decimal("0.01")


def money(value) -> Decimal:
    if isinstance(value, float):
        value = str(value)
    return Decimal(value).quantize(TWOPLACES, rounding=ROUND_HALF_UP)


class ErpPostingError(ValueError):
    """A posting violates chart/balance rules."""


@dataclass
class ErpLine:
    debit: Decimal = Decimal("0.00")
    credit: Decimal = Decimal("0.00")
    role: str = ""
    code: str = ""          # only for user-entered manual journals
    customer_id: Optional[int] = None
    supplier_id: Optional[int] = None
    # Explicit snapshot; None = take it from the account's tax_deductible flag.
    tax_deductible: Optional[bool] = None


class ErpLedger:
    @staticmethod
    def _resolve(db: Session, company_id: int, line: ErpLine) -> Account:
        if line.role:
            account = account_by_role(db, company_id, line.role)
        elif line.code:
            account = (
                db.query(Account)
                .filter(Account.company_id == company_id, Account.code == line.code)
                .one_or_none()
            )
            if account is None:
                raise ErpPostingError(f"الحساب {line.code} غير موجود.")
        else:
            raise ErpPostingError("كل سطر قيد يحتاج دورًا (role) أو كود حساب.")
        return account

    @staticmethod
    def post(
        db: Session,
        *,
        company_id: int,
        entry_date: date,
        reference_type: str,
        description: str,
        lines: list[ErpLine],
        reference_id: Optional[int] = None,
        manual: bool = False,
    ) -> JournalEntry:
        """Post one balanced entry. `manual=True` marks a hand-typed journal
        entry, which is what the control-account rule applies to."""
        if len(lines) < 2:
            raise ErpPostingError("القيد يحتاج سطرين على الأقل.")
        total_debit = sum((money(l.debit) for l in lines), Decimal("0.00"))
        total_credit = sum((money(l.credit) for l in lines), Decimal("0.00"))
        if total_debit != total_credit:
            raise ErpPostingError(f"القيد غير متوازن: مدين {total_debit} ≠ دائن {total_credit}.")
        if total_debit == 0:
            raise ErpPostingError("قيد بقيمة صفر غير مسموح.")

        is_opening = reference_type == "opening_balance"
        resolved: list[tuple[ErpLine, Account]] = []
        for line in lines:
            if money(line.debit) and money(line.credit):
                raise ErpPostingError("السطر لا يكون مدينًا ودائنًا في نفس الوقت.")
            if money(line.debit) < 0 or money(line.credit) < 0:
                raise ErpPostingError("مبالغ القيد لا تكون سالبة.")
            account = ErpLedger._resolve(db, company_id, line)
            if not account.is_postable:
                raise ErpPostingError(
                    f"الحساب {account.code} — {account.name_ar} حساب رئيسي ولا يقبل القيود."
                )
            if manual and not account.allow_manual_posting and not is_opening:
                raise ErpPostingError(
                    f"الحساب {account.code} — {account.name_ar} حساب رقابة، "
                    "يُحدَّث من خلال سجله الفرعي فقط."
                )
            resolved.append((line, account))

        entry = JournalEntry(
            company_id=company_id, entry_date=entry_date,
            reference_type=reference_type, reference_id=reference_id,
            description=description,
        )
        db.add(entry)
        db.flush()

        cash_code = bank_code = None
        try:
            cash_code = account_by_role(db, company_id, "CASH").code
            bank_code = account_by_role(db, company_id, "BANK").code
        except ValueError:
            # شركة على الشجرة القديمة بدون دوري CASH/BANK: النسخة النقدية
            # بتتخطى، وده مقصود — نسجّله للتشخيص بدل ما يختفي.
            logger.debug("cash/bank roles missing for company %s", company_id)

        for line, account in resolved:
            debit, credit = money(line.debit), money(line.credit)
            snapshot = line.tax_deductible
            if snapshot is None:
                if account.tax_deductible == "Y":
                    snapshot = True
                elif account.tax_deductible == "N":
                    snapshot = False
            db.add(JournalEntryLine(
                journal_entry_id=entry.id, account_id=account.id,
                debit=debit, credit=credit,
                customer_id=line.customer_id, supplier_id=line.supplier_id,
                tax_deductible=snapshot,
            ))
            # Keep the cash/bank ledgers in step with the journal (same rule as
            # AccountingService._post): every cash/bank line gets its mirror row.
            if account.code in (cash_code, bank_code):
                db.add((CashTransaction if account.code == cash_code else BankTransaction)(
                    company_id=company_id, journal_entry_id=entry.id,
                    txn_date=entry_date, direction="in" if debit else "out",
                    amount=debit or credit, description=description,
                    reference_type=reference_type,
                ))
        db.flush()
        return entry


# ----------------------------------------------------------------------
# Posting patterns (the ones the spec asks for)
# ----------------------------------------------------------------------
def sale_with_vat(db: Session, *, company_id: int, entry_date: date, net: Decimal,
                  vat: Decimal = Decimal("0"), is_credit: bool = True,
                  method: str = "cash", customer_id: Optional[int] = None,
                  revenue_role: str = "SALES_LOCAL",
                  reference_id: Optional[int] = None, description: str = "بيع") -> JournalEntry:
    net, vat = money(net), money(vat)
    if is_credit and customer_id is None:
        raise ErpPostingError("بيع آجل يجب أن يكون مرتبطًا بعميل.")
    settlement_role = "AR_CONTROL" if is_credit else ("BANK" if method == "bank" else "CASH")
    lines = [
        ErpLine(role=settlement_role, debit=net + vat,
                customer_id=customer_id if is_credit else None),
        ErpLine(role=revenue_role, credit=net),
    ]
    if vat > 0:
        lines.append(ErpLine(role="VAT_OUTPUT", credit=vat))
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="sale", reference_id=reference_id,
                          description=description, lines=lines)


def purchase_with_vat(db: Session, *, company_id: int, entry_date: date, net: Decimal,
                      vat: Decimal = Decimal("0"), is_credit: bool = True,
                      method: str = "cash", supplier_id: Optional[int] = None,
                      debit_role: str = "INVENTORY",
                      reference_id: Optional[int] = None, description: str = "شراء") -> JournalEntry:
    net, vat = money(net), money(vat)
    if is_credit and supplier_id is None:
        raise ErpPostingError("شراء آجل يجب أن يكون مرتبطًا بمورد.")
    settlement_role = "AP_CONTROL" if is_credit else ("BANK" if method == "bank" else "CASH")
    lines = [ErpLine(role=debit_role, debit=net)]
    if vat > 0:
        lines.append(ErpLine(role="VAT_INPUT", debit=vat))
    lines.append(ErpLine(role=settlement_role, credit=net + vat,
                         supplier_id=supplier_id if is_credit else None))
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="purchase", reference_id=reference_id,
                          description=description, lines=lines)


def undocumented_purchase(db: Session, *, company_id: int, entry_date: date,
                           amount: Decimal, is_credit: bool = True,
                           method: str = "cash", supplier_id: Optional[int] = None,
                           withholding: Decimal = Decimal("0"),
                           reference_id: Optional[int] = None,
                           description: str = "مشتريات بدون فاتورة") -> JournalEntry:
    """مورد بدون فاتورة ضريبية: مصروف غير مؤيد بمستندات.

    Dr UNDOCUMENTED_EXPENSE (tax_deductible = false) / Cr cash, bank, or the
    supplier control account. No VAT line is ever posted: the document cannot
    enter any tax return, so booking input VAT on it would be wrong.
    """
    amount = money(amount)
    if amount <= 0:
        raise ErpPostingError("قيمة المصروف غير المؤيد لازم تكون أكبر من صفر.")
    if is_credit and supplier_id is None:
        raise ErpPostingError("شراء بدون فاتورة آجل يجب أن يكون مرتبطًا بمورد.")
    withholding = money(withholding)
    if withholding > amount:
        raise ErpPostingError("ضريبة الخصم أكبر من قيمة المصروف.")
    settlement_role = "AP_CONTROL" if is_credit else ("BANK" if method == "bank" else "CASH")
    lines = [
        ErpLine(role="UNDOCUMENTED_EXPENSE", debit=amount, tax_deductible=False),
        ErpLine(role=settlement_role, credit=amount - withholding,
                supplier_id=supplier_id if is_credit else None),
    ]
    if withholding > 0:
        # الخصم والإضافة التزام على الممول (إحنا) حتى لو المورد مالوش فاتورة.
        lines.append(ErpLine(role="WHT_PAYABLE", credit=withholding))
    return ErpLedger.post(
        db, company_id=company_id, entry_date=entry_date,
        reference_type="purchase", reference_id=reference_id,
        description=description, lines=lines,
    )


def customer_receipt_with_wht(db: Session, *, company_id: int, entry_date: date,
                              gross: Decimal, withholding: Decimal = Decimal("0"),
                              customer_id: int, method: str = "cash",
                              reference_id: Optional[int] = None,
                              description: str = "تحصيل من عميل (خصم وإضافة)") -> JournalEntry:
    """Customer pays net of withholding: Dr cash/bank net + Dr WHT receivable /
    Cr AR gross."""
    gross, withholding = money(gross), money(withholding)
    if customer_id is None:
        raise ErpPostingError("التحصيل يجب أن يكون مرتبطًا بعميل.")
    if withholding > gross:
        raise ErpPostingError("ضريبة الخصم أكبر من إجمالي التحصيل.")
    lines = [ErpLine(role="BANK" if method == "bank" else "CASH", debit=gross - withholding),
             ErpLine(role="AR_CONTROL", credit=gross, customer_id=customer_id)]
    if withholding > 0:
        lines.insert(1, ErpLine(role="WHT_RECEIVABLE", debit=withholding))
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="customer_payment", reference_id=reference_id,
                          description=description, lines=lines)


def supplier_payment_with_wht(db: Session, *, company_id: int, entry_date: date,
                              gross: Decimal, withholding: Decimal = Decimal("0"),
                              supplier_id: int, method: str = "cash",
                              reference_id: Optional[int] = None,
                              description: str = "سداد لمورد (خصم وإضافة)") -> JournalEntry:
    """We pay a supplier net of tax: Dr AP gross / Cr cash/bank net + Cr WHT payable."""
    gross, withholding = money(gross), money(withholding)
    if supplier_id is None:
        raise ErpPostingError("السداد يجب أن يكون مرتبطًا بمورد.")
    if withholding > gross:
        raise ErpPostingError("ضريبة الخصم أكبر من إجمالي السداد.")
    lines = [ErpLine(role="AP_CONTROL", debit=gross, supplier_id=supplier_id),
             ErpLine(role="BANK" if method == "bank" else "CASH", credit=gross - withholding)]
    if withholding > 0:
        lines.append(ErpLine(role="WHT_PAYABLE", credit=withholding))
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="supplier_payment", reference_id=reference_id,
                          description=description, lines=lines)


def settle_vat(db: Session, *, company_id: int, entry_date: date,
               reference_id: Optional[int] = None,
               description: str = "تسوية ضريبة القيمة المضافة") -> Optional[JournalEntry]:
    """Close Output VAT against Input VAT; the difference goes to VAT payable,
    or to the carried-forward credit account when input exceeds output."""
    from app.accounting.erp_reports import role_balance

    output = role_balance(db, company_id, "VAT_OUTPUT")
    inp = role_balance(db, company_id, "VAT_INPUT")
    if output == 0 and inp == 0:
        return None
    lines: list[ErpLine] = []
    if output:
        lines.append(ErpLine(role="VAT_OUTPUT", debit=output))
    if inp:
        lines.append(ErpLine(role="VAT_INPUT", credit=inp))
    difference = output - inp
    if difference > 0:
        lines.append(ErpLine(role="VAT_PAYABLE", credit=difference))
    elif difference < 0:
        lines.append(ErpLine(role="VAT_CREDIT_FORWARD", debit=-difference))
    if len(lines) < 2:
        return None
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="vat_settlement", reference_id=reference_id,
                          description=description, lines=lines)


def depreciate(db: Session, *, company_id: int, entry_date: date, amount: Decimal,
               fa_role: str = "FA_MACHINERY", accdep_role: Optional[str] = None,
               reference_id: Optional[int] = None,
               description: str = "قيد إهلاك") -> JournalEntry:
    """Dr DEPR_EXPENSE / Cr the ACCDEP_* role matching the asset class.
    Land and CWIP are not depreciable, and a missing pair is an error."""
    if fa_role in ("FA_LAND", "FA_CWIP"):
        raise ErpPostingError(f"{fa_role} لا يُستهلك (أرض أو مشروع تحت التنفيذ).")
    accdep_role = accdep_role or fa_role.replace("FA_", "ACCDEP_")
    amount = money(amount)
    if amount <= 0:
        raise ErpPostingError("قيمة الإهلاك يجب أن تكون أكبر من صفر.")
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="depreciation", reference_id=reference_id,
                          description=description,
                          lines=[ErpLine(role="DEPR_EXPENSE", debit=amount),
                                 ErpLine(role=accdep_role, credit=amount)])


def opening_balance(db: Session, *, company_id: int, entry_date: date,
                    lines: list[ErpLine],
                    description: str = "أرصدة افتتاحية") -> JournalEntry:
    """Opening-balance migration: the one manual posting allowed on control
    accounts. Callers must pass balanced role lines (e.g. CASH Dr / AR_CONTROL
    Dr / OWNER_CAPITAL Cr)."""
    return ErpLedger.post(db, company_id=company_id, entry_date=entry_date,
                          reference_type="opening_balance", description=description,
                          lines=lines, manual=True)


__all__ = [
    "ErpLedger", "ErpLine", "ErpPostingError", "money",
    "sale_with_vat", "purchase_with_vat", "customer_receipt_with_wht",
    "supplier_payment_with_wht", "settle_vat", "depreciate", "opening_balance",
]
