"""Patch 11 / item 4 — «حذف حساب» ما بيسيبش بيانات شركة يتيمة."""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.models.base import Base, engine, SessionLocal
from app.models.company import Company, CompanyUser, User
from app.models.parties import Customer
from app.models.documents import SalesInvoice

client = TestClient(app)


@pytest.fixture(autouse=True)
def fresh_db(monkeypatch):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", "boss@example.com")
    yield
    monkeypatch.delenv("PLATFORM_ADMIN_EMAILS", raising=False)


def _register(phone: str, email: str, name: str = "مستخدم") -> dict:
    res = client.post("/auth/register", params={
        "full_name": name, "phone": phone, "email": email,
        "password": "secret123",
    })
    assert res.status_code == 200, res.text
    return res.json()


def _admin_headers() -> dict:
    from app.auth import totp
    data = _register("01500000001", "boss@example.com", "المالك")
    secret = totp.generate_secret()
    with SessionLocal() as db:
        user = db.get(User, data["user_id"])
        user.email_verified = True
        user.totp_enabled = True
        user.totp_secret = secret
        db.commit()
    auth = {"Authorization": f"Bearer {data['access_token']}"}
    session = client.post("/admin/session", json={"code": totp.now_code(secret)},
                          headers=auth)
    assert session.status_code == 200, session.text
    return {**auth, "X-Admin-Session": session.json()["admin_session"]}


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def test_soft_delete_deactivates_and_revokes_sessions():
    admin = _admin_headers()
    target = _register("01500000002", "target@example.com")
    preview = client.get(f"/admin/users/{target['user_id']}/delete-preview",
                         headers=admin)
    assert preview.status_code == 200
    res = client.delete(f"/admin/users/{target['user_id']}", headers=admin)
    assert res.status_code == 200, res.text
    assert res.json()["deactivated"] is True
    assert "purge_after" in res.json()
    with SessionLocal() as db:
        user = db.get(User, target["user_id"])
        assert user.is_active is False
        assert user.deleted_at is not None
    # الجلسة اتلغت والأكونت ما يقدرش يدخل
    assert client.post("/auth/refresh",
                       json={"refresh_token": target["refresh_token"]}).status_code == 401
    assert client.post("/auth/login", data={
        "username": "01500000002", "password": "secret123"}).status_code == 401


def test_purge_requires_email_and_company_confirmation_then_removes_data():
    admin = _admin_headers()
    target = _register("01500000003", "owner@example.com")
    headers = _auth(target["access_token"])
    company = client.post("/companies", params={"name": "ورشة النور"},
                          headers=headers)
    assert company.status_code == 200
    company_id = company.json()["id"]
    assert client.post(f"/companies/{company_id}/customers",
                       params={"name": "عميل تجريبي"},
                       headers=headers).status_code == 200
    with SessionLocal() as db:
        assert db.query(Customer).filter(
            Customer.company_id == company_id).count() == 1

    preview = client.get(f"/admin/users/{target['user_id']}/delete-preview",
                         headers=admin).json()
    assert preview["companies"][0]["name"] == "ورشة النور"

    no_email = client.post(f"/admin/users/{target['user_id']}/purge",
                           json={}, headers=admin)
    assert no_email.status_code == 400

    no_company = client.post(f"/admin/users/{target['user_id']}/purge",
                             json={"confirm_email": "owner@example.com"},
                             headers=admin)
    assert no_company.status_code == 400
    assert no_company.json()["detail"]["code"] == "company_confirmation_required"

    ok = client.post(f"/admin/users/{target['user_id']}/purge",
                     json={"confirm_email": "owner@example.com",
                           "company_names": ["ورشة النور"]},
                     headers=admin)
    assert ok.status_code == 200, ok.text
    assert ok.json()["purged"] is True
    assert ok.json()["companies"] == 1
    with SessionLocal() as db:
        assert db.get(User, target["user_id"]) is None
        assert db.get(Company, company_id) is None
        assert db.query(CompanyUser).filter(
            CompanyUser.company_id == company_id).count() == 0
        assert db.query(Customer).filter(
            Customer.company_id == company_id).count() == 0
        assert db.query(SalesInvoice).filter(
            SalesInvoice.company_id == company_id).count() == 0


def test_platform_admin_cannot_be_deleted(monkeypatch):
    admin = _admin_headers()
    target = _register("01500000005", "boss2@example.com")
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", "boss@example.com,boss2@example.com")
    with SessionLocal() as db:
        user = db.get(User, target["user_id"])
        user.email_verified = True
        db.commit()
    res = client.delete(f"/admin/users/{target['user_id']}", headers=admin)
    assert res.status_code == 400
    res = client.post(f"/admin/users/{target['user_id']}/purge",
                      json={"confirm_email": "boss2@example.com"}, headers=admin)
    assert res.status_code == 400
    with SessionLocal() as db:
        assert db.get(User, target["user_id"]) is not None


def test_retention_job_hard_deletes_after_30_days():
    from datetime import datetime, timedelta, timezone
    from app.maintenance import purge_expired_deleted_users

    target = _register("01500000004", "old@example.com")
    headers = _auth(target["access_token"])
    company_id = client.post("/companies", params={"name": "شركة قديمة"},
                             headers=headers).json()["id"]
    with SessionLocal() as db:
        user = db.get(User, target["user_id"])
        user.deleted_at = datetime.now(timezone.utc) - timedelta(days=31)
        user.is_active = False
        db.commit()
        purged = purge_expired_deleted_users(db)
    assert purged and purged[0]["user_id"] == target["user_id"]
    with SessionLocal() as db:
        assert db.get(User, target["user_id"]) is None
        assert db.get(Company, company_id) is None
