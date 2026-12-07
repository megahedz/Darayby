"""Patch 13 (1) — /health العام ما يسرّبش إعدادات الخدمة.

التشخيص (هل البريد/واتساب مضبوطين، وهل PLATFORM_ADMIN_EMAILS موجود) انتقل
إلى GET /admin/diagnostics خلف بوابة الأدمن، و/health بقى مفتاح واحد.
"""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import datetime, timezone

import pytest
from fastapi.testclient import TestClient

from app.auth import totp
from app.main import app
from app.models.base import Base, engine, SessionLocal
from app.models.company import User

client = TestClient(app)
PASSWORD = "secret123"


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register(phone: str, email: str) -> dict:
    res = client.post("/auth/register", params={
        "full_name": "مالك", "phone": phone, "email": email,
        "password": PASSWORD, "privacy_accepted": True,
    })
    assert res.status_code == 200, res.text
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).one()
        user.email_verified = True
        user.email_verified_at = datetime.now(timezone.utc)
        db.commit()
    return res.json()


def test_public_health_returns_only_status():
    res = client.get("/health")
    assert res.status_code == 200
    assert res.json() == {"status": "ok"}
    assert len(res.json()) == 1


def test_diagnostics_is_404_for_non_admins(monkeypatch):
    monkeypatch.delenv("PLATFORM_ADMIN_EMAILS", raising=False)
    data = _register("01330000001", "notadmin13@example.com")
    res = client.get("/admin/diagnostics", headers=_auth(data["access_token"]))
    assert res.status_code == 404


def test_admin_diagnostics_carries_the_moved_fields(monkeypatch):
    email = "admin13@example.com"
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    data = _register("01330000002", email)
    secret = client.post("/auth/2fa/setup", json={},
                         headers=_auth(data["access_token"])).json()["secret"]
    assert client.post("/auth/2fa/enable", json={"code": totp.now_code(secret)},
                       headers=_auth(data["access_token"])).status_code == 200

    res = client.get("/admin/diagnostics", headers={
        **_auth(data["access_token"]), "X-TOTP-Code": totp.now_code(secret)})
    assert res.status_code == 200, res.text
    body = res.json()
    for key in ("email", "email_channel", "whatsapp", "platform_admin_configured"):
        assert key in body
    assert body["platform_admin_configured"] is True
