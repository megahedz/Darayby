"""Patch 13 (2) — /docs و/redoc و/openapi.json مقفولة في الإنتاج.

في التطوير والاختبار تفضل شغالة (app.openapi() في نفس العملية اختبرته
test_client_contract)، وفي الإنتاج نفس المسارات مش موجودة = 404.
"""
import importlib
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_docs_are_hidden_in_production(monkeypatch):
    import app.main as main_module

    monkeypatch.setenv("HESABATAK_ENV", "production")
    prod = importlib.reload(main_module)
    try:
        c = TestClient(prod.app)
        for path in ("/docs", "/redoc", "/openapi.json"):
            assert c.get(path).status_code == 404, path
        assert c.get("/health").json() == {"status": "ok"}
    finally:
        monkeypatch.delenv("HESABATAK_ENV", raising=False)
        importlib.reload(main_module)


def test_docs_stay_available_outside_production():
    assert client.get("/docs").status_code == 200
    assert client.get("/openapi.json").status_code == 200
    # والعقد في test_client_contract بيقرأ app.openapi() مباشرة — لسه شغال.
    assert app.openapi()["info"]["title"] == "ضرايبي API"
