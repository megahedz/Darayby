"""Patch 13 (5) — أكواد استرداد 2FA: لمرة واحدة، hashes فقط، وحد للمحاولات."""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import datetime, timezone

import pytest
from fastapi.testclient import TestClient

from app.auth import totp
from app.main import app
from app.models.base import Base, engine, SessionLocal
from app.models.company import TotpRecoveryCode, User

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


def _enable_2fa(token: str) -> tuple[str, list[str]]:
    secret = client.post("/auth/2fa/setup", json={}, headers=_auth(token)).json()["secret"]
    res = client.post("/auth/2fa/enable",
                      json={"code": totp.now_code(secret)}, headers=_auth(token))
    assert res.status_code == 200, res.text
    return secret, res.json()["recovery_codes"]


def test_enable_returns_ten_grouped_codes_and_stores_hashes_only():
    data = _register("01330000003", "codes13@example.com")
    _, codes = _enable_2fa(data["access_token"])
    assert len(codes) == 10
    assert all(len(c) == 9 and c[4] == "-" for c in codes)
    assert len(set(codes)) == 10
    with SessionLocal() as db:
        rows = db.query(TotpRecoveryCode).all()
        assert len(rows) == 10
        stored = {r.code_hash for r in rows}
        assert stored.isdisjoint({c.replace("-", "") for c in codes})
        assert all(len(h) == 64 for h in stored)


def test_recovery_code_opens_admin_session_once(monkeypatch):
    email = "recover13@example.com"
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    data = _register("01330000004", email)
    _, codes = _enable_2fa(data["access_token"])
    code = codes[0]

    first = client.post("/admin/session", json={"code": code},
                        headers=_auth(data["access_token"]))
    assert first.status_code == 200, first.text
    assert first.json()["admin_session"]

    again = client.post("/admin/session", json={"code": code},
                        headers=_auth(data["access_token"]))
    assert again.status_code == 401
    assert again.json()["detail"]["code"] == "admin_2fa_code_required"

    me = client.get("/auth/me", headers=_auth(data["access_token"])).json()
    assert me["recovery_codes_remaining"] == 9


def test_wrong_recovery_codes_are_rate_limited(monkeypatch):
    email = "brute13@example.com"
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    data = _register("01330000005", email)
    _enable_2fa(data["access_token"])

    for _ in range(5):
        res = client.post("/admin/session", json={"code": "ABCD-EFGH"},
                          headers=_auth(data["access_token"]))
        assert res.status_code == 401
    blocked = client.post("/admin/session", json={"code": "ABCD-EFGH"},
                          headers=_auth(data["access_token"]))
    assert blocked.status_code == 429


def test_regeneration_invalidates_the_old_set(monkeypatch):
    email = "regen13@example.com"
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    data = _register("01330000006", email)
    secret, old_codes = _enable_2fa(data["access_token"])

    res = client.post("/auth/2fa/recovery-codes/regenerate",
                      json={"password": PASSWORD, "code": totp.now_code(secret)},
                      headers=_auth(data["access_token"]))
    assert res.status_code == 200, res.text
    new_codes = res.json()["recovery_codes"]
    assert len(new_codes) == 10
    assert set(new_codes).isdisjoint(set(old_codes))

    assert client.post("/admin/session", json={"code": old_codes[0]},
                       headers=_auth(data["access_token"])).status_code == 401
    assert client.post("/admin/session", json={"code": new_codes[0]},
                       headers=_auth(data["access_token"])).status_code == 200

    # ولا مسار بيرجّع الأكواد تاني — /auth/me عدد فقط.
    me = client.get("/auth/me", headers=_auth(data["access_token"])).json()
    assert "recovery_codes" not in me
    assert me["recovery_codes_remaining"] == 9


def test_regeneration_needs_password_and_totp():
    data = _register("01330000007", "regenbad13@example.com")
    secret, _ = _enable_2fa(data["access_token"])
    wrong_pw = client.post("/auth/2fa/recovery-codes/regenerate",
                           json={"password": "wrong-pass-1",
                                 "code": totp.now_code(secret)},
                           headers=_auth(data["access_token"]))
    assert wrong_pw.status_code == 400
    wrong_code = client.post("/auth/2fa/recovery-codes/regenerate",
                             json={"password": PASSWORD, "code": "000000"},
                             headers=_auth(data["access_token"]))
    assert wrong_code.status_code == 400


def test_disabling_2fa_wipes_recovery_codes(monkeypatch):
    email = "disable13@example.com"
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    data = _register("01330000008", email)
    _, codes = _enable_2fa(data["access_token"])

    res = client.post("/auth/2fa/disable", json={"password": PASSWORD},
                      headers=_auth(data["access_token"]))
    assert res.status_code == 200, res.text
    with SessionLocal() as db:
        assert db.query(TotpRecoveryCode).count() == 0
    assert client.post("/admin/session", json={"code": codes[0]},
                       headers=_auth(data["access_token"])).status_code == 403
