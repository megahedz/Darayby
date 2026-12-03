"""CORS allowlist + security headers on JSON API responses (patch 2 §3)."""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_json_responses_carry_security_headers():
    res = client.get("/health")
    assert res.status_code == 200
    assert res.headers["x-content-type-options"] == "nosniff"
    assert res.headers["x-frame-options"] == "DENY"
    assert res.headers["referrer-policy"] == "no-referrer"
    assert res.headers["strict-transport-security"].startswith("max-age=31536000")
    assert res.headers["cache-control"] == "no-store"


def test_disallowed_origin_gets_no_cors_headers():
    res = client.get("/health", headers={"Origin": "https://evil.example"})
    assert "access-control-allow-origin" not in res.headers


def test_local_dev_origin_is_allowed_while_not_in_production(monkeypatch):
    monkeypatch.setenv("HESABATAK_ENV", "development")
    res = client.get("/health", headers={"Origin": "http://localhost:3000"})
    assert res.headers.get("access-control-allow-origin") == "http://localhost:3000"


def test_allowed_origins_are_read_from_the_environment(monkeypatch):
    monkeypatch.setenv(
        "ALLOWED_ORIGINS", "https://app.example, https://admin.example/")
    from app.main import allowed_origins

    assert allowed_origins() == ["https://app.example", "https://admin.example"]


def test_no_origins_at_all_when_the_variable_is_empty(monkeypatch):
    monkeypatch.delenv("ALLOWED_ORIGINS", raising=False)
    from app.main import allowed_origins

    assert allowed_origins() == []


def test_web_files_are_not_treated_as_api_json():
    """رؤوس الأمان لا تُمنع بها ملفات الواجهة عن العرض داخل iframe في المتصفح."""
    res = client.get("/health", headers={"Origin": "https://evil.example"})
    assert res.headers.get("content-type", "").startswith("application/json")
