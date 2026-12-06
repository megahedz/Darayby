"""Patch 11 / item 1 — التحقق من الإيميل ما يتخمّنش.

Replay of the reported attack: loop `resend-verification` + 5 wrong
`verify-email` guesses and prove a 429 appears before more than 10 guesses,
verify requires the owner's bearer token, and the response never carries a
token.
"""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import secrets
import pytest
from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.models.company import LoginAttempt, User
from app.main import app

client = TestClient(app)


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str, email: str | None = None) -> tuple[str, int, str]:
    email = email or f"{phone}@example.com"
    res = client.post("/auth/register", params={
        "full_name": "مستخدم", "phone": phone, "email": email,
        "password": "secret123",
    })
    assert res.status_code == 200, res.text
    body = res.json()
    return body["access_token"], body["user_id"], email


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _forget_sends() -> None:
    """Simulate time passing for the 60-second cooldown only — the hourly
    send count and the wrong-guess counter are deliberately left alone."""
    from datetime import datetime, timedelta, timezone
    with SessionLocal() as db:
        db.query(LoginAttempt).filter(
            LoginAttempt.identifier.like("vcode:%")
        ).update(
            {LoginAttempt.created_at: datetime.now(timezone.utc) - timedelta(minutes=5)},
            synchronize_session=False,
        )
        db.commit()


def _existing_code(email: str) -> str:
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).one()
        return user.verification_code


def test_verify_requires_owner_bearer_token():
    token, _, email = _register("01000000101")
    code = _existing_code(email)
    # منت غير مسجّل دخول
    assert client.post("/auth/verify-email",
                       json={"email": email, "code": code}).status_code == 401
    # بتوكن حساب تاني
    other, _, _ = _register("01000000102")
    res = client.post("/auth/verify-email",
                      json={"email": email, "code": code}, headers=_auth(other))
    assert res.status_code == 400
    assert "access_token" not in res.json()


def test_verify_success_returns_no_token():
    token, _, email = _register("01000000103")
    code = _existing_code(email)
    res = client.post("/auth/verify-email",
                      json={"email": email, "code": code}, headers=_auth(token))
    assert res.status_code == 200
    assert "access_token" not in res.json()
    assert "refresh_token" not in res.json()


def test_resend_unknown_email_generic_and_same_status():
    known_token, _, known_email = _register("01000000104")
    # أول إرسال مسموح للاتنين (الـ register بيبعت كود بس مش بيسجّل حدث إرسال)
    a = client.post("/auth/resend-verification",
                    json={"email": known_email},
                    headers={"X-Forwarded-For": "10.0.0.1"})
    b = client.post("/auth/resend-verification",
                    json={"email": "nobody-here@example.com"},
                    headers={"X-Forwarded-For": "10.0.0.1"})
    assert a.status_code == b.status_code == 200
    assert a.json() == b.json()


def test_resend_has_60_second_cooldown():
    _, _, email = _register("01000000105")
    assert client.post("/auth/resend-verification", json={"email": email}).status_code == 200
    assert client.post("/auth/resend-verification", json={"email": email}).status_code == 429


def test_resend_max_three_codes_per_hour():
    _, _, email = _register("01000000106")
    statuses = []
    for _ in range(4):
        _forget_sends()
        statuses.append(
            client.post("/auth/resend-verification", json={"email": email}).status_code
        )
    assert statuses[:3] == [200, 200, 200]
    assert statuses[3] == 429


def test_bruteforce_loop_gets_429_before_more_than_10_guesses():
    token, _, email = _register("01000000107")
    guesses = 0
    saw_429 = False
    for _ in range(10):  # 10 rounds × 5 guesses = 50 attempts if nothing stopped us
        _forget_sends()
        res = client.post("/auth/resend-verification", json={"email": email})
        if res.status_code == 429:
            continue
        for _ in range(5):
            guesses += 1
            res = client.post("/auth/verify-email",
                              json={"email": email, "code": "000000" if _existing_code(email) != "000000" else "111111"},
                              headers=_auth(token))
            if res.status_code == 429:
                saw_429 = True
                break
        if saw_429:
            break
    assert saw_429, f"no 429 after {guesses} wrong guesses"
    assert guesses <= 11, f"429 only appeared after {guesses} guesses"


def test_resend_does_not_reset_wrong_guess_counter():
    token, _, email = _register("01000000108")
    code = _existing_code(email)
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(5):
        client.post("/auth/verify-email", json={"email": email, "code": wrong},
                    headers=_auth(token))
    # كود جديد مسموح بعد الـ cooldown
    _forget_sends()
    assert client.post("/auth/resend-verification",
                       json={"email": email}).status_code == 200
    # لسه الكود الجديد له 5 محاولات، لكن العدّاد اليومي اتحفظ
    with SessionLocal() as db:
        today = db.query(LoginAttempt).filter(
            LoginAttempt.identifier == f"vwrong:{email}").count()
    assert today == 5
    for _ in range(5):
        client.post("/auth/verify-email", json={"email": email, "code": wrong},
                    headers=_auth(token))
    with SessionLocal() as db:
        today = db.query(LoginAttempt).filter(
            LoginAttempt.identifier == f"vwrong:{email}").count()
    assert today == 10
    # الحد اليومي اشتغل: حتى الكود الصحيح مرفوض بـ 429 لحد بكرة
    good = _existing_code(email)
    res = client.post("/auth/verify-email", json={"email": email, "code": good},
                      headers=_auth(token))
    assert res.status_code == 429


def test_register_duplicate_message_is_generic():
    _register("01000000109", "dup@example.com")
    phone_dup = client.post("/auth/register", params={
        "full_name": "تاني", "phone": "01000000109",
        "email": "fresh@example.com", "password": "secret123"})
    email_dup = client.post("/auth/register", params={
        "full_name": "تالت", "phone": "01000000110",
        "email": "dup@example.com", "password": "secret123"})
    assert phone_dup.status_code == email_dup.status_code == 400
    assert phone_dup.json()["detail"] == email_dup.json()["detail"]
