"""
Patch 10 — اختبارات عبر HTTP الحقيقي:

  * لوحة الإدارة: أدمن بدون 2FA ياخد 403 admin_2fa_setup_required (مش 404)،
    كود غلط/ناقص 401 admin_2fa_code_required، دخول قديم 401
    admin_fresh_login_required، وغير الأدمن 404 دائمًا.
  * كود TOTP حقيقي (بيتولّد من السر) — مفيش monkeypatch لـ verify.
  * جلسة إدارة 15 دقيقة: بتشتغل، مربوطة بالتوكن، وبتمنع طلب الكود كل مرة.
  * «حسابي»: تغيير الاسم، تغيير كلمة المرور، وإلغاء التوكنات القديمة.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import time
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from app.auth import totp
from app.main import app
from app.models.base import Base, engine, SessionLocal
from app.models.company import User

client = TestClient(app)


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str, email: str | None = None, password: str = "secret123",
              name: str = "مالك") -> dict:
    email = email or f"{phone}@example.com"
    res = client.post("/auth/register", params={
        "full_name": name, "phone": phone, "email": email,
        "password": password, "privacy_accepted": True,
    })
    assert res.status_code == 200, res.text
    return res.json()


def _admin_token(monkeypatch, phone: str, email: str, enable_2fa: bool = True):
    """أدمن منصة حقيقي: إيميل موثّق + (اختياريًا) 2FA مفعّل بسر حقيقي."""
    data = _register(phone, email)
    with SessionLocal() as db:
        user = db.query(User).filter(User.email == email).one()
        user.email_verified = True
        user.email_verified_at = datetime.now(timezone.utc)
        if enable_2fa:
            user.totp_secret = totp.generate_secret()
            user.totp_enabled = True
        db.commit()
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    return data["access_token"], email


def _secret_for(email: str) -> str:
    with SessionLocal() as db:
        return db.query(User).filter(User.email == email).one().totp_secret


def _code(email: str) -> str:
    return totp.now_code(_secret_for(email))


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


# ------------------------------------------------------------------ الأدمن
def test_normal_user_gets_404(monkeypatch):
    monkeypatch.delenv("PLATFORM_ADMIN_EMAILS", raising=False)
    data = _register("01300000001")
    res = client.get("/admin/users", headers=_auth(data["access_token"]))
    assert res.status_code == 404
    assert client.post("/admin/session", json={"code": "123456"},
                       headers=_auth(data["access_token"])).status_code == 404


def test_admin_without_2fa_gets_setup_required(monkeypatch):
    token, _ = _admin_token(monkeypatch, "01300000002", "admin2@example.com",
                            enable_2fa=False)
    res = client.get("/admin/users", headers=_auth(token))
    assert res.status_code == 403, res.text
    assert res.json()["detail"]["code"] == "admin_2fa_setup_required"
    # نفس السلوك على /admin/session — الشاشة تفتح إعداد 2FA.
    res = client.post("/admin/session", json={"code": "123456"}, headers=_auth(token))
    assert res.status_code == 403
    assert res.json()["detail"]["code"] == "admin_2fa_setup_required"


def test_admin_wrong_and_missing_code(monkeypatch):
    token, email = _admin_token(monkeypatch, "01300000003", "admin3@example.com")
    missing = client.get("/admin/users", headers=_auth(token))
    assert missing.status_code == 401
    assert missing.json()["detail"]["code"] == "admin_2fa_code_required"
    wrong = client.get("/admin/users", headers={**_auth(token), "X-TOTP-Code": "000000"})
    assert wrong.status_code == 401
    assert wrong.json()["detail"]["code"] == "admin_2fa_code_required"


def test_admin_real_totp_code_opens_panel(monkeypatch):
    token, email = _admin_token(monkeypatch, "01300000004", "admin4@example.com")
    res = client.get("/admin/users", headers={**_auth(token), "X-TOTP-Code": _code(email)})
    assert res.status_code == 200, res.text


def test_admin_session_token_works_and_is_bound(monkeypatch):
    token, email = _admin_token(monkeypatch, "01300000005", "admin5@example.com")
    res = client.post("/admin/session", json={"code": _code(email)}, headers=_auth(token))
    assert res.status_code == 200, res.text
    session = res.json()["admin_session"]
    assert res.json()["expires_in"] == 900
    # بعد الجلسة: مفيش كود في الهيدر وبرضه 200.
    assert client.get("/admin/users", headers={
        **_auth(token), "X-Admin-Session": session}).status_code == 200
    # جلسة من حساب تاني/توكن تاني مرفوضة (الاتنين أدمن في البيئة هنا).
    other, _ = _admin_token(monkeypatch, "01300000006", "admin6@example.com")
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", f"{email},admin6@example.com")
    assert client.get("/admin/users", headers={
        **_auth(other), "X-Admin-Session": session}).status_code == 401
    # توكن جلسة مزوّر مرفوض.
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    assert client.get("/admin/users", headers={
        **_auth(token), "X-Admin-Session": session + "x"}).status_code == 401


def test_admin_session_expires(monkeypatch):
    token, email = _admin_token(monkeypatch, "01300000007", "admin7@example.com")
    from jose import jwt
    from app.auth.security import SECRET_KEY, ALGORITHM, token_jti
    expired = jwt.encode({
        "sub": "1", "typ": "admin_session", "ajti": token_jti(token),
        "iat": datetime.now(timezone.utc) - timedelta(hours=1),
        "exp": datetime.now(timezone.utc) - timedelta(minutes=1),
    }, SECRET_KEY, algorithm=ALGORITHM)
    res = client.get("/admin/users", headers={
        **_auth(token), "X-Admin-Session": expired})
    assert res.status_code == 401
    assert res.json()["detail"]["code"] == "admin_2fa_code_required"


def test_admin_old_login_requires_fresh_login(monkeypatch):
    from app.auth.security import SECRET_KEY, ALGORITHM
    from jose import jwt
    token, email = _admin_token(monkeypatch, "01300000008", "admin8@example.com")
    with SessionLocal() as db:
        uid = db.query(User).filter(User.email == email).one().id
    old = jwt.encode({
        "sub": str(uid),
        "iat": datetime.now(timezone.utc) - timedelta(minutes=30),
        "exp": datetime.now(timezone.utc) + timedelta(hours=1),
        "jti": "old-login",
    }, SECRET_KEY, algorithm=ALGORITHM)
    res = client.get("/admin/users", headers={
        **_auth(old), "X-TOTP-Code": _code(email)})
    assert res.status_code == 401
    assert res.json()["detail"]["code"] == "admin_fresh_login_required"


def test_admin_require_2fa_env_switch(monkeypatch):
    """ADMIN_REQUIRE_2FA=0 مؤقت: يفتح اللوحة للأدمن بدون 2FA فقط."""
    token, _ = _admin_token(monkeypatch, "01300000009", "admin9@example.com",
                            enable_2fa=False)
    monkeypatch.setenv("ADMIN_REQUIRE_2FA", "0")
    assert client.get("/admin/users", headers=_auth(token)).status_code == 200
    # غير الأدمن يفضل 404 — المفتاح ما بيكشفش اللوحة.
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", "someone-else@example.com")
    assert client.get("/admin/users", headers=_auth(token)).status_code == 404


# ------------------------------------------------------------------ «حسابي»
def test_profile_name_update_and_validation():
    data = _register("01300000010", name="محمد")
    headers = _auth(data["access_token"])
    res = client.patch("/auth/profile", json={"full_name": "  محمد   مجاهد "}, headers=headers)
    assert res.status_code == 200, res.text
    assert res.json()["full_name"] == "محمد مجاهد"
    assert client.get("/auth/me", headers=headers).json()["full_name"] == "محمد مجاهد"
    for bad in ("", "م", "user@example.com", "01012345678", "+201012345678"):
        res = client.patch("/auth/profile", json={"full_name": bad}, headers=headers)
        assert res.status_code == 400, (bad, res.text)


def test_me_includes_created_at():
    data = _register("01300000011")
    body = client.get("/auth/me", headers=_auth(data["access_token"])).json()
    assert body["created_at"]


def test_change_password_wrong_current_is_counted():
    data = _register("01300000012")
    headers = _auth(data["access_token"])
    for _ in range(5):
        res = client.post("/auth/change-password", json={
            "current_password": "wrong-pass1", "new_password": "newpass123"},
            headers=headers)
        assert res.status_code == 400
    res = client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "newpass123"}, headers=headers)
    assert res.status_code == 429


def test_change_password_policy_and_old_password():
    data = _register("01300000013")
    headers = _auth(data["access_token"])
    # ضعيفة
    res = client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "12345678"}, headers=headers)
    assert res.status_code == 400 and "حرف" in res.json()["detail"]
    # نفس القديمة
    res = client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "secret123"}, headers=headers)
    assert res.status_code == 400
    # الإيميل ككلمة مرور
    res = client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "01300000013@example.com"},
        headers=headers)
    assert res.status_code == 400
    # غير مسجل دخول
    assert client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "newpass123"}).status_code == 401


def test_change_password_success_revokes_old_tokens():
    data = _register("01300000014")
    old_token = data["access_token"]
    time.sleep(1.1)  # التوكن القديم لازم يبقى أقدم من لحظة التغيير
    res = client.post("/auth/change-password", json={
        "current_password": "secret123", "new_password": "newpass123"},
        headers=_auth(old_token))
    assert res.status_code == 200, res.text
    fresh = res.json()["access_token"]
    assert client.get("/auth/me", headers=_auth(fresh)).status_code == 200
    assert client.get("/auth/me", headers=_auth(old_token)).status_code == 401
    # الدخول بكلمة المرور الجديدة بس
    assert client.post("/auth/login", data={
        "username": "01300000014", "password": "newpass123"}).status_code == 200
    assert client.post("/auth/login", data={
        "username": "01300000014", "password": "secret123"}).status_code == 401


def test_logout_all_invalidates_older_tokens():
    data = _register("01300000015")
    old_token = data["access_token"]
    time.sleep(1.1)
    res = client.post("/auth/logout-all", headers=_auth(old_token))
    assert res.status_code == 200, res.text
    fresh = res.json()["access_token"]
    assert client.get("/auth/me", headers=_auth(old_token)).status_code == 401
    assert client.get("/auth/me", headers=_auth(fresh)).status_code == 200
