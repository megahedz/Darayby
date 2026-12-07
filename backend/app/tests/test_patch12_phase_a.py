"""Patch 12 / Phase A — idempotent writes, change tracking, delta pull.

Covers the server contract the offline client depends on:
  * one document per Idempotency-Key, 409 for a key reused with another request;
  * every write lands in the change stream with a per-company cursor;
  * a full snapshot paginates with a stable cursor and nothing is lost between
    pages;
  * a cancelled invoice is a tombstone with its notice;
  * role filtering (payroll/WHT only for owner+accountant) and masked national
    IDs;
  * two companies never see each other's rows;
  * locked periods come back with the Arabic `period_locked` reason;
  * the 90-day idempotency purge.
"""
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.maintenance import purge_expired_idempotency_keys
from app.models import Company
from app.models.base import Base, SessionLocal, engine, utcnow
from app.models.documents import PurchaseInvoice, SalesInvoice
from app.models.journal import JournalEntry
from app.models.payroll import Employee
from app.models.sync import IdempotencyKey

client = TestClient(app)
PASSWORD = "secret123"


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str) -> str:
    res = client.post("/auth/register", params={
        "full_name": "مستخدم", "phone": phone,
        "email": f"{phone}@example.com", "password": PASSWORD,
    })
    assert res.status_code == 200, res.text
    return res.json()["access_token"]


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _company(token: str, name: str = "شركة المزامنة") -> int:
    res = client.post("/companies", params={"name": name}, headers=_auth(token))
    assert res.status_code == 200, res.text
    return res.json()["id"]


@pytest.fixture()
def owner():
    token = _register("01000000001")
    return token, _company(token)


def _pull(token: str, company_id: int, **params) -> dict:
    res = client.get(
        f"/companies/{company_id}/sync/pull", params=params, headers=_auth(token)
    )
    assert res.status_code == 200, res.text
    return res.json()


def _sale(token: str, company_id: int, amount: str = "100", key: str | None = None):
    headers = _auth(token)
    if key:
        headers["Idempotency-Key"] = key
    return client.post(
        f"/companies/{company_id}/operations/sale",
        params={"amount": amount, "method": "cash"},
        headers=headers,
    )


# ------------------------------------------------------------------ idempotency
def test_same_key_twice_creates_one_invoice_and_one_entry(owner):
    token, company_id = owner
    key = "retry-0001-abcd"

    first = _sale(token, company_id, "250.00", key)
    assert first.status_code == 200, first.text
    second = _sale(token, company_id, "250.00", key)
    assert second.status_code == 200, second.text
    assert second.json() == first.json()
    assert second.headers.get("Idempotent-Replayed") == "true"

    with SessionLocal() as db:
        assert db.query(SalesInvoice).count() == 1
        assert db.query(JournalEntry).filter(JournalEntry.reference_type == "sale").count() == 1


def test_same_key_with_different_body_is_409(owner):
    token, company_id = owner
    key = "retry-0002-abcd"
    assert _sale(token, company_id, "100", key).status_code == 200
    conflict = _sale(token, company_id, "150", key)
    assert conflict.status_code == 409
    assert conflict.json()["code"] == "idempotency_conflict"
    with SessionLocal() as db:
        assert db.query(SalesInvoice).count() == 1


def test_idempotency_keys_are_scoped_per_company(owner):
    token, first_company = owner
    second_company = _company(token, "الشركة التانية")
    key = "retry-0003-abcd"
    assert _sale(token, first_company, "70", key).status_code == 200
    assert _sale(token, second_company, "70", key).status_code == 200
    with SessionLocal() as db:
        assert db.query(SalesInvoice).count() == 2


def test_idempotency_keys_older_than_90_days_are_purged(owner):
    _, company_id = owner
    with SessionLocal() as db:
        db.add(IdempotencyKey(
            company_id=company_id, key="old-key-1234", endpoint="/x",
            request_hash="0" * 64, response_status=200, response_body="{}",
            created_at=utcnow() - timedelta(days=91),
        ))
        db.commit()
        assert purge_expired_idempotency_keys(db) == 1
        assert db.query(IdempotencyKey).count() == 0


# --------------------------------------------------------------- change stream
def test_every_write_gets_a_per_company_change_seq(owner):
    token, company_id = owner
    assert client.post(
        f"/companies/{company_id}/customers", params={"name": "عميل نقدي"},
        headers=_auth(token),
    ).status_code == 200
    _sale(token, company_id, "40", "seq-key-0001")

    with SessionLocal() as db:
        company = db.get(Company, company_id)
        assert company.change_seq is not None
        customer = db.query(SalesInvoice).one()
        assert customer.change_seq is not None


def test_pull_returns_snapshot_paginates_and_cursor_is_stable(owner):
    token, company_id = owner
    for index in range(3):
        assert client.post(
            f"/companies/{company_id}/customers",
            params={"name": f"عميل {index}"}, headers=_auth(token),
        ).status_code == 200

    seen_customers: set[int] = set()
    cursor = "0"
    pages = 0
    while True:
        page = _pull(token, company_id, cursor=cursor, limit=50,
                     include_reports="false")
        pages += 1
        assert page["cursor"] == cursor
        seen_customers.update(row["id"] for row in page["entities"].get("customers", []))
        if not page["has_more"]:
            cursor = page["next_cursor"]
            break
        cursor = page["next_cursor"]
        assert pages < 100, "pagination did not terminate"
    assert len(seen_customers) == 3
    # Full snapshot (first page) carries the company row and the lookup tables.
    first = _pull(token, company_id, cursor="0", limit=500, include_reports="false")
    assert first["entities"]["company"][0]["id"] == company_id
    assert "vat_commodity_codes" in first["lookups"]

    # A cursor at the end returns no changes at all and does not move.
    empty = _pull(token, company_id, cursor=cursor, include_reports="false")
    assert empty["entities"] == {}
    assert empty["next_cursor"] == cursor
    assert empty["has_more"] is False


def test_pull_delivers_the_invoice_with_its_lines(owner):
    token, company_id = owner
    product = client.post(
        f"/companies/{company_id}/products",
        params={"name": "صنف", "selling_price": "50", "purchase_price": "20"},
        headers=_auth(token),
    )
    assert product.status_code == 200, product.text
    product_id = product.json()["id"]
    res = client.post(
        f"/companies/{company_id}/operations/sale",
        params={"amount": "50", "method": "cash", "items_json":
                f'[{{"product_id": {product_id}, "quantity": "1", "unit_price": "50"}}]'},
        headers=_auth(token),
    )
    assert res.status_code == 200, res.text
    invoice_id = res.json()["invoice_id"]

    page = _pull(token, company_id, cursor="0", limit=500, include_reports="false")
    invoices = {row["id"]: row for row in page["entities"]["sales_invoices"]}
    assert invoice_id in invoices
    assert len(invoices[invoice_id]["items"]) == 1
    assert invoices[invoice_id]["items"][0]["quantity"] == "1.000"


def test_cancelled_invoice_arrives_as_tombstone_with_its_notice(owner):
    token, company_id = owner
    created = _sale(token, company_id, "120", "cancel-key-01")
    invoice_id = created.json()["invoice_id"]
    cursor = _pull(token, company_id, cursor="0", limit=500,
                   include_reports="false")["next_cursor"]

    cancel = client.post(
        f"/companies/{company_id}/operations/sales-invoices/{invoice_id}/cancel",
        json={"reason": "غلط في الفاتورة"}, headers=_auth(token),
    )
    assert cancel.status_code == 200, cancel.text
    notice_number = cancel.json()["notice_number"]

    page = _pull(token, company_id, cursor=cursor, limit=500, include_reports="false")
    invoices = page["entities"]["sales_invoices"]
    original = next(row for row in invoices if row["id"] == invoice_id)
    assert original["status"] == "voided"
    assert original["cancel_reason"] == "غلط في الفاتورة"
    notice = next(row for row in invoices if row["reverses_document_id"] == invoice_id)
    assert notice["invoice_number"] == notice_number


# ------------------------------------------------------------------ role rules
def test_payroll_and_national_ids_are_role_limited(owner):
    token, company_id = owner
    created = client.post(
        f"/companies/{company_id}/customers",
        params={"name": "عميل هوية", "national_id_or_passport": "29001011234567"},
        headers=_auth(token),
    )
    assert created.status_code == 200, created.text
    employee = client.post(
        f"/companies/{company_id}/employees",
        json={"full_name": "موظف", "national_id": "29001011234567"},
        headers=_auth(token),
    )
    assert employee.status_code == 200, employee.text

    owner_view = _pull(token, company_id, cursor="0", limit=500, include_reports="false")
    assert owner_view["role"] == "owner"
    assert owner_view["entities"]["employees"][0]["full_name"] == "موظف"
    owner_customer = owner_view["entities"]["customers"][0]
    assert owner_customer["national_id_or_passport"] == "29001011234567"
    owner_reports = _pull(token, company_id, cursor="0", limit=500,
                          include_reports="true")
    assert "dashboard" in owner_reports["snapshots"]

    data_entry_token = _register("01000000002")
    added = client.post(
        f"/companies/{company_id}/team/add",
        params={"phone": "01000000002", "role": "data_entry"},
        headers=_auth(token),
    )
    assert added.status_code == 200, added.text

    limited = _pull(data_entry_token, company_id, cursor="0", limit=500,
                    include_reports="false")
    assert limited["role"] == "data_entry"
    assert "employees" not in limited["entities"]
    assert "payroll_runs" not in limited["entities"]
    assert "wht_deductions" not in limited["entities"]
    assert limited["entities"]["customers"][0]["national_id_or_passport"] == "****"
    limited_reports = _pull(data_entry_token, company_id, cursor="0", limit=500,
                            include_reports="true")
    assert "dashboard" not in limited_reports["snapshots"]


def test_two_companies_never_see_each_others_rows(owner):
    token, first = owner
    second = _company(token, "شركة تانية")
    client.post(f"/companies/{first}/customers", params={"name": "عميل أول"},
                headers=_auth(token))
    client.post(f"/companies/{second}/customers", params={"name": "عميل تاني"},
                headers=_auth(token))

    first_rows = _pull(token, first, cursor="0", limit=500, include_reports="false")
    second_rows = _pull(token, second, cursor="0", limit=500, include_reports="false")
    assert [row["name"] for row in first_rows["entities"]["customers"]] == ["عميل أول"]
    assert [row["name"] for row in second_rows["entities"]["customers"]] == ["عميل تاني"]
    assert first_rows["entities"]["company"][0]["id"] == first
    assert second_rows["entities"]["company"][0]["id"] == second


# --------------------------------------------------------------- error reasons
def test_locked_period_rejection_carries_the_arabic_code(owner):
    token, company_id = owner
    period = __import__("datetime").date.today().strftime("%Y-%m")
    locked = client.post(
        f"/companies/{company_id}/tax-returns/vat-sales/submit",
        params={"period": period}, headers=_auth(token),
    )
    assert locked.status_code == 200, locked.text

    res = _sale(token, company_id, "90", "locked-key-01")
    assert res.status_code == 400, res.text
    body = res.json()
    assert body["code"] == "period_locked"
    assert "مقفولة" in body["detail"]
    assert res.headers["X-Error-Code"] == "period_locked"
    with SessionLocal() as db:
        assert db.query(SalesInvoice).count() == 0
        assert db.query(PurchaseInvoice).count() == 0


def test_client_without_idempotency_key_keeps_the_old_error_body(owner):
    token, company_id = owner
    period = __import__("datetime").date.today().strftime("%Y-%m")
    client.post(
        f"/companies/{company_id}/tax-returns/vat-sales/submit",
        params={"period": period}, headers=_auth(token),
    )
    res = _sale(token, company_id, "90")
    assert res.status_code == 400
    assert isinstance(res.json()["detail"], str)
    assert "code" not in res.json()


def test_employee_delete_is_a_soft_delete_visible_as_change(owner):
    token, company_id = owner
    created = client.post(
        f"/companies/{company_id}/employees", json={"full_name": "موظف مؤقت"},
        headers=_auth(token),
    )
    employee_id = created.json()["id"]
    cursor = _pull(token, company_id, cursor="0", limit=500,
                   include_reports="false")["next_cursor"]
    assert client.delete(
        f"/companies/{company_id}/employees/{employee_id}", headers=_auth(token)
    ).status_code == 200
    page = _pull(token, company_id, cursor=cursor, include_reports="false")
    changed = next(row for row in page["entities"]["employees"] if row["id"] == employee_id)
    assert changed["is_active"] is False
    assert changed["change_seq"] > int(cursor)
    with SessionLocal() as db:
        assert db.query(Employee).filter(Employee.id == employee_id).count() == 1
