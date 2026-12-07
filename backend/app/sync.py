"""Patch 12 (Phase A) — server-side change tracking and the delta-pull API.

Design in one paragraph
-----------------------
Every table the app mirrors locally inherits `SyncableMixin`: one nullable
`change_seq` drawn from a per-company counter (`company_change_counters`).
A SQLAlchemy `before_flush` hook stamps that number on every new/updated
mirrored row, so no existing write endpoint has to remember to do it — and a
row that was hard-deleted before this patch still carries its last seq, while
new deletions are tombstones (`deleted_at` / `status`) that flow through the
same stream. `GET /companies/{id}/sync/pull?cursor=` returns rows with a
greater seq, merged across entities, ordered by seq, paginated by a global
limit with an opaque `next_cursor` — so pagination is stable even when a row
changes between two pages.

The server remains the only source of numbers and accounting logic: changes
carry the ORM values the API already returns (encrypted columns decrypt on
load for authorised roles), and the pull adds read-only snapshots (dashboard,
notifications, ETA lookup tables) that are not part of the cursor stream.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timezone
from decimal import Decimal
from enum import Enum as PyEnum

from sqlalchemy import event, text
from sqlalchemy import inspect as sa_inspect
from sqlalchemy.orm import Session, undefer

from app.models.accounts import Account
from app.models.base import SessionLocal, SyncableMixin
from app.models.company import Company
from app.models.documents import (
    Expense, ExpenseCategory, Payment, PurchaseInvoice, PurchaseInvoiceItem,
    SalesInvoice, SalesInvoiceItem,
)
from app.models.inventory import Product
from app.models.misc import AppSetting
from app.models.operations import (
    BankAccount, BankTransaction, CashTransaction, FinancialYear, FixedAsset,
)
from app.models.parties import Customer, Supplier
from app.models.payroll import (
    Employee, EmployeeSalaryComponent, PayrollLine, PayrollLineItem, PayrollRun,
    PayrollSettings, PayrollTaxBracket,
)
from app.models.tax import (
    TaxPeriodLock, TaxReturnExport, VatCommodityCode, VatScheduleGood,
    WhtDeduction, WhtDeductionType, WhtRate, WhtTransactionNature,
)

ALL_ROLES = frozenset({"owner", "accountant", "staff", "data_entry"})
PRIVILEGED = frozenset({"owner", "accountant"})
README_ROLES = frozenset({"owner", "accountant", "staff"})

# Columns that are far too large to mirror (the generated return file itself).
SKIP_COLUMNS = {"content"}
MASKED = "****"


@dataclass(frozen=True)
class Child:
    """Rows nested inside a parent payload (invoice lines, payroll lines…)."""

    key: str
    model: type
    parent_fk: str
    nested: tuple["Child", ...] = ()


@dataclass(frozen=True)
class Entity:
    key: str
    model: type
    roles: frozenset = ALL_ROLES
    sensitive: tuple[str, ...] = ()
    children: tuple[Child, ...] = ()
    # True for the company row itself (no company_id column, its id IS the key)
    is_company: bool = field(default=False)


ENTITIES: tuple[Entity, ...] = (
    Entity("company", Company, is_company=True),
    Entity("settings", AppSetting),
    Entity("accounts", Account),
    Entity("customers", Customer, sensitive=("national_id_or_passport",)),
    Entity("suppliers", Supplier, sensitive=("national_id_or_passport",)),
    Entity("products", Product),
    Entity(
        "sales_invoices", SalesInvoice,
        children=(Child("items", SalesInvoiceItem, "sales_invoice_id"),),
    ),
    Entity(
        "purchase_invoices", PurchaseInvoice,
        children=(Child("items", PurchaseInvoiceItem, "purchase_invoice_id"),),
    ),
    Entity("payments", Payment),
    Entity("expenses", Expense),
    Entity("expense_categories", ExpenseCategory),
    Entity("bank_accounts", BankAccount),
    Entity("fixed_assets", FixedAsset),
    Entity("financial_years", FinancialYear),
    Entity("cash_transactions", CashTransaction),
    Entity("bank_transactions", BankTransaction),
    Entity("tax_period_locks", TaxPeriodLock),
    Entity("wht_rates", WhtRate),
    Entity("wht_deductions", WhtDeduction, roles=PRIVILEGED,
           sensitive=("payee_national_id",)),
    Entity(
        "employees", Employee, roles=PRIVILEGED,
        children=(Child("components", EmployeeSalaryComponent, "employee_id"),),
    ),
    Entity(
        "payroll_settings", PayrollSettings, roles=PRIVILEGED,
        children=(Child("brackets", PayrollTaxBracket, "settings_id"),),
    ),
    Entity(
        "payroll_runs", PayrollRun, roles=PRIVILEGED,
        children=(Child(
            "lines", PayrollLine, "run_id",
            nested=(Child("items", PayrollLineItem, "line_id"),),
        ),),
    ),
    Entity("tax_return_exports", TaxReturnExport, roles=PRIVILEGED),
)

# Only the company row has no company_id; every other entity does.
COMPANY_SCOPED = tuple(e for e in ENTITIES if not e.is_company)


# ------------------------------------------------------------------ sequences
def allocate_seq(session: Session, company_id: int, count: int = 1) -> int:
    """Reserve `count` consecutive sequence values; returns the first one.

    One round-trip on Postgres and modern SQLite (ON CONFLICT … RETURNING).
    The increment lives in the caller's transaction: a rolled-back document
    also rolls its sequence back, which is fine — sequence values only have to
    be increasing, not gapless.
    """
    statement = text(
        "INSERT INTO company_change_counters (company_id, last_seq) "
        "VALUES (:company_id, :count) "
        "ON CONFLICT (company_id) DO UPDATE "
        "SET last_seq = company_change_counters.last_seq + :count "
        "RETURNING last_seq"
    )
    try:
        last = session.execute(statement, {"company_id": company_id, "count": count}).scalar_one()
        return int(last) - count + 1
    except Exception:  # noqa: BLE001 — very old SQLite without RETURNING
        row = session.execute(
            text("SELECT last_seq FROM company_change_counters WHERE company_id = :c"),
            {"c": company_id},
        ).fetchone()
        if row is None:
            session.execute(
                text("INSERT INTO company_change_counters (company_id, last_seq) VALUES (:c, :n)"),
                {"c": company_id, "n": count},
            )
            return 1
        start = int(row[0]) + 1
        session.execute(
            text("UPDATE company_change_counters SET last_seq = :n WHERE company_id = :c"),
            {"n": start + count - 1, "c": company_id},
        )
        return start


def _sync_company_id(obj) -> int | None:
    if isinstance(obj, Company):
        return obj.id
    company_id = getattr(obj, "company_id", None)
    return company_id if company_id is not None else None


@event.listens_for(Session, "before_flush")
def _stamp_change_seq(session: Session, flush_context, instances) -> None:  # noqa: ARG001
    """Give every new/changed mirrored row the next per-company sequence.

    Runs before the INSERT/UPDATE, inside the same transaction. `session.info`
    guards re-entry (the backfill sets it while assigning explicitly).
    """
    if session.info.get("sync_seq_busy"):
        return
    pending: dict[int, list] = {}
    for obj in list(session.new) + list(session.dirty):
        if not isinstance(obj, SyncableMixin):
            continue
        company_id = _sync_company_id(obj)
        if company_id is None:
            continue  # a brand-new Company has no id yet — handled by pull
        pending.setdefault(company_id, []).append(obj)
    if not pending:
        return
    session.info["sync_seq_busy"] = True
    try:
        for company_id, rows in pending.items():
            start = allocate_seq(session, company_id, len(rows))
            for offset, obj in enumerate(rows):
                obj.change_seq = start + offset
    except Exception as exc:  # noqa: BLE001 — never break a business write
        print(f"[sync] could not assign change_seq: {exc!r}", flush=True)
    finally:
        session.info.pop("sync_seq_busy", None)


def backfill_change_seq(db: Session | None = None, batch: int = 200) -> int:
    """One-time idempotent backfill for rows that predate `change_seq`.

    Without it every existing invoice/customer would be invisible to a client
    that pulls with a cursor. Runs at startup (after the schema pass) and is
    cheap on a second run: the query finds nothing.
    """
    own_session = db is None
    db = db or SessionLocal()
    filled = 0
    try:
        db.info["sync_seq_busy"] = True
        company_ids = [row[0] for row in db.query(Company.id).all()]
        for company_id in company_ids:
            for entity in ENTITIES:
                try:
                    filled += _backfill_entity(db, company_id, entity, batch)
                except Exception as exc:  # noqa: BLE001 — a missing old table is fine
                    db.rollback()
                    print(f"[sync] backfill skipped {entity.key}: {exc!r}", flush=True)
    finally:
        db.info.pop("sync_seq_busy", None)
        if own_session:
            db.close()
    return filled


def _backfill_entity(db: Session, company_id: int, entity: Entity, batch: int) -> int:
    model = entity.model
    total = 0
    while True:
        query = db.query(model).filter(model.change_seq.is_(None))
        if entity.is_company:
            query = query.filter(model.id == company_id)
        else:
            query = query.filter(model.company_id == company_id)
        rows = query.order_by(model.id).limit(batch).all()
        if not rows:
            return total
        start = allocate_seq(db, company_id, len(rows))
        for offset, row in enumerate(rows):
            row.change_seq = start + offset
        db.flush()
        db.commit()
        total += len(rows)


# ---------------------------------------------------------------- serialising
def _json_value(value):
    if value is None or isinstance(value, (bool, int, float, str)):
        return value
    if isinstance(value, Decimal):
        return format(value, "f")
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    if isinstance(value, PyEnum):
        return value.value
    if isinstance(value, bytes):
        return None
    return str(value)


def _serialize(obj, sensitive: tuple[str, ...] = ()) -> dict:
    data: dict = {}
    for prop in sa_inspect(type(obj)).column_attrs:
        if prop.key in SKIP_COLUMNS:
            continue
        data[prop.key] = _json_value(getattr(obj, prop.key))
    for name in sensitive:
        if name in data and data[name] is not None:
            data[name] = MASKED
    return data


def _attach_children(db: Session, entity: Entity, payloads: list[dict]) -> None:
    _attach_lists(db, entity.children, payloads)


def _attach_lists(db: Session, children: tuple[Child, ...], payloads: list[dict]) -> None:
    """Fetch children in one query per level and nest them in their parent."""
    if not payloads or not children:
        return
    parent_ids = [row["id"] for row in payloads]
    for child in children:
        fk = getattr(child.model, child.parent_fk)
        rows = (
            db.query(child.model)
            .filter(fk.in_(parent_ids))
            .order_by(child.model.id)
            .all()
        )
        grouped: dict[int, list[dict]] = {}
        for row in rows:
            grouped.setdefault(getattr(row, child.parent_fk), []).append(_serialize(row))
        for group in grouped.values():
            _attach_lists(db, child.nested, group)
        for payload in payloads:
            payload[child.key] = grouped.get(payload["id"], [])


# --------------------------------------------------------------------- lookup
def _lookups(db: Session) -> dict:
    return {
        "vat_commodity_codes": [
            _serialize(row) for row in db.query(VatCommodityCode)
            .filter(VatCommodityCode.is_active.is_(True)).order_by(VatCommodityCode.code).all()
        ],
        "vat_schedule_goods": [
            _serialize(row) for row in db.query(VatScheduleGood)
            .order_by(VatScheduleGood.new_code).all()
        ],
        "wht_transaction_natures": [
            _serialize(row) for row in db.query(WhtTransactionNature)
            .order_by(WhtTransactionNature.code).all()
        ],
        "wht_deduction_types": [
            _serialize(row) for row in db.query(WhtDeductionType)
            .order_by(WhtDeductionType.code).all()
        ],
    }


def _snapshots(db: Session, company_id: int, role: str, include_reports: bool) -> dict:
    """Live payloads that are not row-based (Home cards and alerts).

    They are recomputed from the same server engine the online screens use —
    the client never derives them locally. Heavy report screens keep caching
    the payload of their own endpoint when online; `dashboard` is the one the
    offline Home needs on every sync.
    """
    from app.main import dashboard as build_dashboard, notifications as build_notifications

    snapshots: dict = {}
    try:
        snapshots["notifications"] = build_notifications(company_id=company_id, db=db)
    except Exception as exc:  # noqa: BLE001 — a snapshot must not fail the pull
        print(f"[sync] notifications snapshot failed: {exc!r}", flush=True)
    if include_reports and role in README_ROLES:
        try:
            snapshots["dashboard"] = build_dashboard(company_id=company_id, db=db)
        except Exception as exc:  # noqa: BLE001
            print(f"[sync] dashboard snapshot failed: {exc!r}", flush=True)
    return snapshots


# ----------------------------------------------------------------------- pull
def pull(
    db: Session,
    *,
    company_id: int,
    cursor: int = 0,
    limit: int = 100,
    role: str = "owner",
    include_reports: bool = True,
) -> dict:
    """Return every mirrored row changed after `cursor`, plus the next cursor."""
    role = role if role in ALL_ROLES else "staff"
    limit = max(1, min(int(limit), 500))
    cursor = max(0, int(cursor))

    # The company row is not a stream row: its id is its key, and a company
    # created before change tracking has no seq yet. It is sent with the first
    # snapshot (cursor 0) and again whenever settings change gives it a seq.
    company = db.get(Company, company_id)
    company_payload = None
    if company is not None:
        seq = company.change_seq
        if seq is not None and seq > cursor:
            company_payload = _serialize(company)
        elif seq is None and cursor == 0:
            company_payload = _serialize(company)

    merged: list[tuple[int, Entity, object]] = []
    has_more = False
    for entity in ENTITIES:
        if entity.is_company or role not in entity.roles:
            continue
        model = entity.model
        rows = (
            db.query(model)
            .options(undefer(model.change_seq))
            .filter(model.company_id == company_id, model.change_seq > cursor)
            .order_by(model.change_seq.asc(), model.id.asc())
            .limit(limit + 1)
            .all()
        )
        if len(rows) > limit:
            has_more = True
            rows = rows[:limit]
        for row in rows:
            merged.append((row.change_seq, entity, row))

    merged.sort(key=lambda item: (item[0], item[1].key, getattr(item[2], "id", 0)))
    page = merged[:limit]
    if len(merged) > limit:
        has_more = True
    next_cursor = page[-1][0] if page else cursor

    changes: dict[str, list[dict]] = {}
    if company_payload is not None:
        changes["company"] = [company_payload]
    for seq, entity, row in page:
        changes.setdefault(entity.key, []).append(row)

    for entity in ENTITIES:
        rows = changes.get(entity.key)
        if not rows or entity.is_company:
            continue
        payloads = [
            _serialize(row, entity.sensitive if role not in PRIVILEGED else ())
            for row in rows
        ]
        changes[entity.key] = payloads
        _attach_children(db, entity, payloads)

    response = {
        "server_time": datetime.now(timezone.utc).isoformat(),
        "cursor": str(cursor),
        "next_cursor": str(next_cursor),
        "has_more": has_more,
        "role": role,
        "entities": changes,
    }
    if cursor == 0:
        # Static reference lists the screens need while offline. Sent with the
        # initial snapshot only; they are not part of the cursor stream.
        response["lookups"] = _lookups(db)
    response["snapshots"] = _snapshots(db, company_id, role, include_reports)
    return response
