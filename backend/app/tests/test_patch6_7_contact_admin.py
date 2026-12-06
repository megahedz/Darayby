"""
Patch 6 + Patch 7 — اختبارات عبر HTTP الحقيقي (TestClient):

  * «تواصل معنا»: تخزين الرسالة، التحقق من الحقول، معدل الإرسال
    (3/ساعة و10/يوم)، منع التكرار، وتسليم البريد في الخلفية.
  * التسليم: هيدرز منظفة من CR/LF (حماية حقن الهيدر)، ورابط wa.me
    ممنوع تمامًا.
  * لوحة الإدارة /admin/*: 404 لغير الأدمن (مش 403)، والحقول
    المسموحة فقط في الاستجابة، وتدقيق لكل عرض وكل فعل.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app import support_delivery
from app.main import app
from app.models.base import Base, engine, SessionLocal
from app.models.company import SupportMessage, User
from app.models.misc import PlatformAuditLog

client = TestClient(app)

ALLOWED_USER_FIELDS = {
    "id", "company", "email", "phone", "registered_at", "last_seen",
    "status", "user_count",
}
STATUS_VALUES = {"أونلاين", "نشط", "متوقف", "جديد"}


@pytest.fixture(autouse=True)
def fresh_db(monkeypatch):
    # Patch totp.verify to always return True for admin tests
    import app.auth.totp as _totp
    monkeypatch.setattr(_totp, "verify", lambda secret, code, window=1: True)
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str, email: str | None = None) -> dict:
    email = email or f"{phone}@example.com"
    res = client.post("/auth/register", params={
        "full_name": "مالك", "phone": phone, "email": email,
        "password": "secret123", "privacy_accepted": True,
    })
    assert res.status_code == 200, res.text
    return res.json()


def _company(token: str) -> tuple[int, dict]:
    headers = {"Authorization": f"Bearer {token}"}
    res = client.post("/companies", params={"name": "شركة الاختبار"}, headers=headers)
    assert res.status_code == 200, res.text
    return res.json()["id"], headers


def _send(headers: dict, company_id: int, **overrides) -> object:
    body = {
        "topic": "inquiry",
        "message": "عندي استفسار بسيط عن البرنامج",
        "reply_channel": "email",
        "reply_contact": "user@example.com",
    }
    body.update(overrides)
    return client.post(f"/companies/{company_id}/support/messages",
                       params=body, headers=headers)


# --------------------------------------------------------------- Patch 6
def test_support_message_stored_and_skipped_without_smtp():
    data = _register("01100000001")
    cid, headers = _company(data["access_token"])
    res = _send(headers, cid)
    assert res.status_code == 200, res.text
    payload = res.json()
    assert payload["status"] == "created"
    assert payload["delivery_status"] in {"pending", "skipped", "sent", "failed"}
    with SessionLocal() as db:
        row = db.get(SupportMessage, payload["id"])
        assert row is not None
        assert row.reply_channel == "email"
        assert row.status == "new"
        # من غير SMTP/واتساب: skipped — الرسالة محفوظة والطلب نجح.
        assert row.delivery_status == "skipped"


def test_support_message_requires_login():
    res = client.post("/companies/1/support/messages", params={
        "topic": "inquiry", "message": "رسالة بدون تسجيل دخول",
        "reply_channel": "email", "reply_contact": "user@example.com",
    })
    assert res.status_code == 401


def test_support_message_validations():
    data = _register("01100000002")
    cid, headers = _company(data["access_token"])
    assert _send(headers, cid, topic="unknown").status_code == 400
    assert _send(headers, cid, reply_channel="sms").status_code == 400
    assert _send(headers, cid, message="قصيرة").status_code == 400
    assert _send(headers, cid, reply_contact="").status_code == 400
    assert _send(headers, cid, reply_contact="not-an-email").status_code == 400
    assert _send(headers, cid, reply_channel="whatsapp",
                 reply_contact="12345").status_code == 400


def test_support_rate_limit_three_per_hour():
    data = _register("01100000003")
    cid, headers = _company(data["access_token"])
    for i in range(3):
        assert _send(headers, cid, message=f"رسالة رقم {i} للاختبار").status_code == 200
    res = _send(headers, cid, message="رسالة رابعة للاختبار")
    assert res.status_code == 429


def test_support_duplicate_within_a_minute_refused():
    data = _register("01100000004")
    cid, headers = _company(data["access_token"])
    assert _send(headers, cid).status_code == 200
    res = _send(headers, cid)  # نفس النص في أقل من دقيقة
    assert res.status_code == 400
    assert "قبل" in res.json()["detail"]


def test_support_delivery_marks_sent_when_email_would_succeed(monkeypatch):
    money = _register("01100000005")
    cid, headers = _company(money["access_token"])
    monkeypatch.setattr(support_delivery, "send_email", lambda *a, **k: True)
    monkeypatch.setattr(support_delivery, "email_configured", lambda: True)
    res = _send(headers, cid, message="رسالة لازم تتسلّم بالإيميل")
    assert res.status_code == 200
    with SessionLocal() as db:
        row = db.get(SupportMessage, res.json()["id"])
        assert row.delivery_status == "sent"


def test_email_delivery_failure_keeps_row_failed(monkeypatch):
    data = _register("01100000006")
    cid, headers = _company(data["access_token"])
    monkeypatch.setattr(support_delivery, "send_email", lambda *a, **k: False)
    monkeypatch.setattr(support_delivery, "send_whatsapp", lambda *a, **k: False)
    monkeypatch.setattr(support_delivery, "email_configured", lambda: True)
    monkeypatch.setattr(support_delivery, "time", type("T", (), {"sleep": staticmethod(lambda s: None)}))
    res = _send(headers, cid, message="رسالة لازم تفشل في التسليم")
    assert res.status_code == 200
    with SessionLocal() as db:
        row = db.get(SupportMessage, res.json()["id"])
        assert row.delivery_status == "failed"
        assert row.delivery_attempts >= 1


def test_email_headers_cannot_be_injected():
    cleaned = support_delivery._clean_header("a@b.com\r\nBcc: attacker@example.com")
    assert "\r" not in cleaned and "\n" not in cleaned


def test_owner_contact_never_appears_in_server_responses():
    """الاستجابة مش فيها أي إيميل للمالك — البيانات في متغيرات بيئة فقط."""
    data = _register("01100000007")
    cid, headers = _company(data["access_token"])
    res = _send(headers, cid, message="نتأكد إن رد السيرفر نظيف")
    text = res.text
    for key in ("SUPPORT_TO_EMAIL", "SMTP_PASSWORD", "wa.me", "WHATSAPP_TOKEN"):
        assert key not in text


def test_no_whatsapp_web_links_in_source():
    app_dir = Path(__file__).resolve().parents[1]
    for path in app_dir.rglob("*.py"):
        if "static" in path.parts:
            continue
        # support_delivery.py والاختبار نفسه بيحذّروا منه نصًا — مش بيستخدموه.
        if path.name in ("support_delivery.py", Path(__file__).name):
            continue
        assert "wa.me" not in path.read_text(encoding="utf-8", errors="ignore")


# --------------------------------------------------------------- Patch 7
def _admin_token(monkeypatch, phone: str, email: str) -> str:
    data = _register(phone, email)
    # verification_code is no longer returned in register response;
    # retrieve it from the database directly.
    from app.models.base import SessionLocal
    db = SessionLocal()
    user = db.query(User).filter(User.email == email).first()
    code = user.verification_code
    # Enable TOTP (2FA) for platform admin access
    user.totp_enabled = True
    user.totp_secret = "JBSWY3DPEHPK3PXP"
    db.commit()
    db.close()
    res = client.post("/auth/verify-email", json={
        "code": code, "email": email,
    }, headers={"Authorization": f"Bearer {data['access_token']}"})
    assert res.status_code == 200, res.text
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", email)
    # verify-email no longer returns access_token; use the one from register
    return data["access_token"]


def test_admin_routes_are_404_for_normal_users():
    data = _register("01200000001")
    headers = {"Authorization": f"Bearer {data['access_token']}"}
    for path in ("/admin/users", "/admin/stats", "/admin/support/messages",
                 "/admin/support/unread-count", "/admin/users.csv"):
        res = client.get(path, headers=headers)
        assert res.status_code == 404, (path, res.text)


def test_admin_requires_verified_email(monkeypatch):
    data = _register("01200000002")
    monkeypatch.setenv("PLATFORM_ADMIN_EMAILS", "01200000002@example.com")
    headers = {"Authorization": f"Bearer {data['access_token']}"}
    # الإيميل مش متحقق منه بعد → 404.
    assert client.get("/admin/users", headers=headers).status_code == 404


def test_admin_lists_only_allowed_fields(monkeypatch):
    token = _admin_token(monkeypatch, "01200000003", "admin3@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    res = client.get("/admin/users", headers=headers)
    assert res.status_code == 200, res.text
    rows = res.json()
    assert rows, "المفروض يظهر مستخدم واحد على الأقل"
    for row in rows:
        assert set(row) <= ALLOWED_USER_FIELDS
        assert row["status"] in STATUS_VALUES

    stats = client.get("/admin/stats", headers=headers)
    assert stats.status_code == 200
    body = stats.json()
    assert {"total_users", "total_companies", "registrations", "online_now",
            "active_7d", "stopped", "new_users", "companies_without_documents",
            "platform_split", "app_versions", "retention_weeks"} <= set(body)


def test_admin_never_returns_invoice_or_money_fields(monkeypatch):
    token = _admin_token(monkeypatch, "01200000004", "admin4@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    forbidden = {
        "invoices", "journal", "balance", "balances", "customers", "suppliers",
        "salaries", "employees", "national_id", "tax_card_no", "bank", "files",
        "amount", "vat", "salary", "products", "reports",
    }

    def walk(value):
        if isinstance(value, dict):
            for key, inner in value.items():
                assert key.lower() not in forbidden, key
                walk(inner)
        elif isinstance(value, list):
            for item in value:
                walk(item)

    walk(client.get("/admin/users", headers=headers).json())
    walk(client.get("/admin/stats", headers=headers).json())
    walk(client.get("/admin/support/messages", headers=headers).json())


def test_admin_actions_are_audited(monkeypatch):
    token = _admin_token(monkeypatch, "01200000005", "admin5@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    assert client.get("/admin/users", headers=headers).status_code == 200
    with SessionLocal() as db:
        actions = {row.action for row in db.query(PlatformAuditLog).all()}
    assert "view_users" in actions


def test_admin_support_inbox_and_status_update(monkeypatch):
    user_data = _register("01200000006")
    cid, user_headers = _company(user_data["access_token"])
    sent = _send(user_headers, cid, topic="problem",
                 message="البرنامج بيهنج عند حفظ الفاتورة")
    assert sent.status_code == 200

    token = _admin_token(monkeypatch, "01200000007", "admin7@example.com")
    admin_headers = {"Authorization": f"Bearer {token}"}
    inbox = client.get("/admin/support/messages", headers=admin_headers)
    assert inbox.status_code == 200
    rows = inbox.json()
    assert len(rows) == 1
    assert rows[0]["topic_label"] == "مشكلة في البرنامج"

    unread = client.get("/admin/support/unread-count", headers=admin_headers)
    assert unread.json()["unread"] == 1

    updated = client.post(
        f"/admin/support/messages/{rows[0]['id']}/status",
        params={"status": "replied"}, headers=admin_headers,
    )
    assert updated.status_code == 200
    assert client.get("/admin/support/unread-count",
                      headers=admin_headers).json()["unread"] == 0


def test_admin_deactivate_user_audited(monkeypatch):
    target = _register("01200000008")
    token = _admin_token(monkeypatch, "01200000009", "admin9@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    res = client.post(f"/admin/users/{target['user_id']}/deactivate", headers=headers)
    assert res.status_code == 200
    with SessionLocal() as db:
        assert db.get(User, target["user_id"]).is_active is False
        actions = {row.action for row in db.query(PlatformAuditLog).all()}
    assert "deactivate_user" in actions


def test_me_reports_platform_admin_flag(monkeypatch):
    token = _admin_token(monkeypatch, "01200000010", "admin10@example.com")
    head = {"Authorization": f"Bearer {token}"}
    body = client.get("/auth/me", headers=head).json()
    assert body["is_platform_admin"] is True
    assert body["email_verified"] is True

    normal = _register("01200000011")
    body = client.get("/auth/me", headers={
        "Authorization": f"Bearer {normal['access_token']}"}).json()
    assert body["is_platform_admin"] is False


def test_admin_self_deactivation_refused(monkeypatch):
    token = _admin_token(monkeypatch, "01200000012", "admin12@example.com")
    head = {"Authorization": f"Bearer {token}"}
    me = client.get("/auth/me", headers=head).json()
    res = client.post(f"/admin/users/{me['id']}/deactivate", headers=head)
    assert res.status_code == 404


def test_signup_requires_privacy_acceptance():
    res = client.post("/auth/register", params={
        "full_name": "مالك", "phone": "01200000013",
        "email": "p13@example.com", "password": "secret123",
        "privacy_accepted": False,
    })
    assert res.status_code == 400


def test_signup_stores_privacy_version_and_verifies_email():
    data = _register("01200000014")
    with SessionLocal() as db:
        user = db.get(User, data["user_id"])
        assert user.privacy_accepted_at is not None
        assert user.privacy_policy_version
        code = user.verification_code
    res = client.post("/auth/verify-email", json={
        "code": code, "email": "01200000014@example.com",
    }, headers={"Authorization": f"Bearer {data['access_token']}"})
    assert res.status_code == 200
    with SessionLocal() as db:
        assert db.get(User, data["user_id"]).email_verified is True
