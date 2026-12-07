"""Patch 11 / item 2 — access token قصير + refresh token بيتجدّد + إلغاء حقيقي."""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import time

import pytest
from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.models.company import RefreshToken, User
from app.main import app
from app.auth import security as auth_security

client = TestClient(app)


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str, email: str | None = None) -> dict:
    email = email or f"{phone}@example.com"
    res = client.post("/auth/register", params={
        "full_name": "مستخدم", "phone": phone, "email": email,
        "password": "secret123",
    })
    assert res.status_code == 200, res.text
    return res.json()


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture()
def monkeypatch_short_access(monkeypatch):
    monkeypatch.setattr(auth_security, "ACCESS_TOKEN_EXPIRE_MINUTES", 30)
    yield


def test_login_returns_short_access_and_refresh():
    data = _register("01100000001")
    assert "refresh_token" in data
    assert data["expires_in"] == 30 * 60
    res = client.post("/auth/login", data={
        "username": "01100000001", "password": "secret123"})
    assert res.status_code == 200
    body = res.json()
    assert body["expires_in"] == 30 * 60
    assert body["refresh_token"] and body["refresh_token"] != data["refresh_token"]
    # التوكن مخزّن hashed فقط
    with SessionLocal() as db:
        stored = [r.token_hash for r in db.query(RefreshToken).all()]
    assert body["refresh_token"] not in stored
    assert len(stored[0]) == 64


def test_refresh_rotates_and_reuse_revokes_family():
    data = _register("01100000002")
    first = data["refresh_token"]
    res = client.post("/auth/refresh", json={"refresh_token": first})
    assert res.status_code == 200, res.text
    second = res.json()["refresh_token"]
    assert second != first
    # القديم اتلغى — استخدامه تاني = كشف سرقة: يلغي العائلة كلها
    reuse = client.post("/auth/refresh", json={"refresh_token": first})
    assert reuse.status_code == 401
    after = client.post("/auth/refresh", json={"refresh_token": second})
    assert after.status_code == 401
    # والـ access الجديد اللي كان اتاخد في التدوير اتلغى كمان
    with SessionLocal() as db:
        assert db.query(RefreshToken).filter(
            RefreshToken.revoked_at.is_(None)).count() == 0


def test_refresh_rejects_unknown_and_expired():
    data = _register("01100000003")
    assert client.post("/auth/refresh",
                       json={"refresh_token": "not-a-token"}).status_code == 401
    with SessionLocal() as db:
        row = db.query(RefreshToken).filter(
            RefreshToken.user_id == data["user_id"]).one()
        row.expires_at = row.expires_at.replace(year=2000)
        db.commit()
    assert client.post("/auth/refresh",
                       json={"refresh_token": data["refresh_token"]}).status_code == 401


def test_expired_access_token_is_rejected(monkeypatch):
    data = _register("01100000004")
    monkeypatch.setattr(auth_security, "ACCESS_TOKEN_EXPIRE_MINUTES", -1)
    expired = auth_security.create_access_token(user_id=data["user_id"])
    res = client.get("/auth/me", headers=_auth(expired))
    assert res.status_code == 401
    # والـ refresh بيجيب access جديد شغال
    res = client.post("/auth/refresh", json={"refresh_token": data["refresh_token"]})
    assert res.status_code == 200
    monkeypatch.setattr(auth_security, "ACCESS_TOKEN_EXPIRE_MINUTES", 30)
    fresh = client.post("/auth/refresh", json={"refresh_token": res.json()["refresh_token"]})
    assert client.get("/auth/me",
                      headers=_auth(fresh.json()["access_token"])).status_code == 200


def _active_tokens(user_id: int) -> int:
    with SessionLocal() as db:
        return db.query(RefreshToken).filter(
            RefreshToken.user_id == user_id,
            RefreshToken.revoked_at.is_(None)).count()


def test_change_password_revokes_every_other_session():
    data = _register("01100000005")
    other = client.post("/auth/login", data={
        "username": "01100000005", "password": "secret123"}).json()
    time.sleep(1.1)
    res = client.post("/auth/change-password",
                      json={"current_password": "secret123",
                            "new_password": "newsecret123"},
                      headers=_auth(data["access_token"]))
    assert res.status_code == 200, res.text
    assert "refresh_token" in res.json()
    # جلسة الجهاز التاني اتلغت
    assert client.post("/auth/refresh",
                       json={"refresh_token": other["refresh_token"]}).status_code == 401
    # والجهاز الحالي لسه شغال
    assert client.post("/auth/refresh",
                       json={"refresh_token": res.json()["refresh_token"]}).status_code == 200


def test_logout_all_revokes_all_refresh_tokens():
    data = _register("01100000006")
    other = client.post("/auth/login", data={
        "username": "01100000006", "password": "secret123"}).json()
    res = client.post("/auth/logout-all", headers=_auth(data["access_token"]))
    assert res.status_code == 200
    assert client.post("/auth/refresh",
                       json={"refresh_token": other["refresh_token"]}).status_code == 401
    assert client.post("/auth/refresh",
                       json={"refresh_token": data["refresh_token"]}).status_code == 401
    assert client.post("/auth/refresh",
                       json={"refresh_token": res.json()["refresh_token"]}).status_code == 200


def test_logout_revokes_that_device_only():
    data = _register("01100000007")
    other = client.post("/auth/login", data={
        "username": "01100000007", "password": "secret123"}).json()
    assert client.post("/auth/logout",
                       json={"refresh_token": other["refresh_token"]}).status_code == 200
    assert client.post("/auth/refresh",
                       json={"refresh_token": other["refresh_token"]}).status_code == 401
    assert client.post("/auth/refresh",
                       json={"refresh_token": data["refresh_token"]}).status_code == 200


def test_logout_revokes_whole_family_after_rotation():
    """الخروج من التطبيق بعد تدوير: التوكن القديم والجديد الاتنين مرفوضين.

    التطبيق بيبعت آخر refresh token معاه (اللي اتولد في التدوير)، والسيرفر
    بيلغي العائلة كلها — فمفيش توكن من نفس الجهاز يفضل شغال.
    """
    data = _register("01100000010")
    first = data["refresh_token"]
    rotated = client.post("/auth/refresh", json={"refresh_token": first})
    assert rotated.status_code == 200, rotated.text
    latest = rotated.json()["refresh_token"]

    assert client.post("/auth/logout",
                       json={"refresh_token": latest}).status_code == 200

    # القديم (قبل التدوير) والجديد (اللي اتبعت في الخروج) — الاتنين 401.
    assert client.post("/auth/refresh",
                       json={"refresh_token": first}).status_code == 401
    assert client.post("/auth/refresh",
                       json={"refresh_token": latest}).status_code == 401
    assert _active_tokens(data["user_id"]) == 0
    # مفيش توكنات صالحة تانية لنفس المستخدم بعد الخروج.
    with SessionLocal() as db:
        assert db.query(RefreshToken).filter(
            RefreshToken.user_id == data["user_id"],
            RefreshToken.revoked_at.is_(None)).count() == 0


def test_logout_is_idempotent_without_token():
    assert client.post("/auth/logout", json={}).status_code == 200
    assert client.post("/auth/logout",
                       json={"refresh_token": "unknown"}).status_code == 200


def test_email_change_revokes_sessions_and_returns_new_one():
    data = _register("01100000008", "old8@example.com")
    # حساب قديم بدون إيميل — complete-profile هو مسار تغيير بيانات الاتصال.
    with SessionLocal() as db:
        db.get(User, data["user_id"]).email = None
        db.commit()
    res = client.post("/auth/complete-profile",
                      params={"email": "new8@example.com", "phone": "01100000008"},
                      headers=_auth(data["access_token"]))
    assert res.status_code == 200, res.text
    assert client.post("/auth/refresh",
                       json={"refresh_token": data["refresh_token"]}).status_code == 401
    assert "refresh_token" in res.json()
    assert client.post("/auth/refresh",
                       json={"refresh_token": res.json()["refresh_token"]}).status_code == 200


def test_deactivated_user_cannot_refresh(monkeypatch):
    data = _register("01100000009")
    with SessionLocal() as db:
        user = db.get(User, data["user_id"])
        user.is_active = False
        db.commit()
    assert client.post("/auth/refresh",
                       json={"refresh_token": data["refresh_token"]}).status_code == 401
