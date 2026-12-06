"""المصادقة الثنائية من أولها لآخرها — بنفس شكل الطلبات اللي بيبعتها التطبيق.

الخطأ اللي الاختبارات دي بتحرسه: `enable_2fa(code: str = Body(...))` من غير
`embed=True` كان متوقع نص خام، والتطبيق بيبعت `{"code": "..."}` → 422 دايمًا
وزر «تفعيل» ما كانش بيشتغل أبدًا.

الاختبارات بتبعت JSON object حرفيًا زي `api_client.dart`، وبكود TOTP حقيقي
متولّد من السر (مفيش monkeypatch لـ verify).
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


def _register(phone: str, email: str) -> dict:
    res = client.post("/auth/register", params={
        "full_name": "مالك", "phone": phone, "email": email,
        "password": PASSWORD, "privacy_accepted": True,
    })
    assert res.status_code == 200, res.text
    return res.json()


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _verified_user(phone: str, email: str) -> dict:
    data = _register(phone, email)
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).one()
        user.email_verified = True
        user.email_verified_at = datetime.now(timezone.utc)
        db.commit()
    return data


def _setup(token: str) -> str:
    # التطبيق: _postJson('/auth/2fa/setup', const {})
    res = client.post("/auth/2fa/setup", json={}, headers=_auth(token))
    assert res.status_code == 200, res.text
    secret = res.json()["secret"]
    assert secret
    assert res.json()["otpauth_uri"].startswith("otpauth://totp/")
    return secret


def test_enable_disable_uses_json_objects_not_raw_strings(monkeypatch):
    """setup → enable(200) → /admin/session(200) → disable(200)."""
    email = "owner2fa@example.com"
    data = _verified_user("01320000001", email)
    token = data["access_token"]
    secret = _setup(token)

    # بالظبط اللي api_client.enable2fa بيبعته: {"code": "..."}
    res = client.post("/auth/2fa/enable", json={"code": totp.now_code(secret)},
                      headers=_auth(token))
    assert res.status_code == 200, res.text
    assert res.status_code != 422
    assert res.json()["totp_enabled"] is True

    # الحساب بقى أدمن منصة بعد التوثيق والـ2FA → جلسة إدارة بكود حقيقي.
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    res = client.post("/admin/session",
                      json={"code": totp.now_code(secret)}, headers=_auth(token))
    assert res.status_code == 200, res.text
    assert res.json()["admin_session"]
    session = res.json()["admin_session"]
    assert client.get("/admin/users", headers={
        **_auth(token), "X-Admin-Session": session}).status_code == 200

    # وبالظبط اللي api_client.disable2fa بيبعته: {"password": "..."}
    res = client.post("/auth/2fa/disable", json={"password": PASSWORD},
                      headers=_auth(token))
    assert res.status_code == 200, res.text
    assert res.json()["totp_enabled"] is False

    # بعد الإيقاف: السر اتشال والأدمن ما يقدرش يفتح جلسة تانية.
    res = client.post("/admin/session",
                      json={"code": totp.now_code(secret)}, headers=_auth(token))
    assert res.status_code == 403
    assert res.json()["detail"]["code"] == "admin_2fa_setup_required"


def test_enable_with_wrong_code_returns_arabic_400():
    data = _verified_user("01320000002", "wrong2fa@example.com")
    token = data["access_token"]
    _setup(token)

    res = client.post("/auth/2fa/enable", json={"code": "000000"},
                      headers=_auth(token))
    # 400 برسالة عربية — مش 422 (صيغة) ولا 500.
    assert res.status_code == 400, res.text
    detail = res.json()["detail"]
    assert isinstance(detail, str)
    assert detail == "كود المصادقة غير صحيح."
    assert any("\u0600" <= ch <= "\u06ff" for ch in detail)

    # والتفعيل ما اتمش: /auth/me لسه بيقول موقوفة.
    me = client.get("/auth/me", headers=_auth(token))
    assert me.status_code == 200
    assert me.json()["totp_enabled"] is False


def test_enable_before_setup_is_400():
    data = _register("01320000003", "nosetup@example.com")
    res = client.post("/auth/2fa/enable", json={"code": "123456"},
                      headers=_auth(data["access_token"]))
    assert res.status_code == 400, res.text
    assert res.json()["detail"] == "ابدأ إعداد المصادقة الثنائية أولاً."


def test_disable_with_wrong_password_is_arabic_400():
    data = _verified_user("01320000004", "dis2fa@example.com")
    token = data["access_token"]
    secret = _setup(token)
    assert client.post("/auth/2fa/enable", json={"code": totp.now_code(secret)},
                       headers=_auth(token)).status_code == 200

    res = client.post("/auth/2fa/disable", json={"password": "wrong-pass-1"},
                      headers=_auth(token))
    assert res.status_code == 400, res.text
    assert res.json()["detail"] == "كلمة المرور غير صحيحة."
    # ولسه مفعّلة.
    assert client.get("/auth/me", headers=_auth(token)).json()["totp_enabled"] is True


def test_old_raw_string_body_is_now_rejected_as_missing_field():
    """توثيق الفرق: النص الخام مكانش بيشتغل أصلًا (422)؛ الشكل الصح object.

    الاختبار ده بيقفل الباب على رجوع `Body(...)` بدون `embed`: لو حد شال
    embed، الطلب الصح (object) هيرجع 422 والاختبار الأول هيفشل.
    """
    data = _verified_user("01320000005", "shape2fa@example.com")
    token = data["access_token"]
    secret = _setup(token)
    code = totp.now_code(secret)

    raw = client.post("/auth/2fa/enable", json=code, headers=_auth(token))
    assert raw.status_code == 422

    ok = client.post("/auth/2fa/enable", json={"code": code}, headers=_auth(token))
    assert ok.status_code == 200, ok.text
