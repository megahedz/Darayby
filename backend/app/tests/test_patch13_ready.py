"""Patch 13 (3) — GET /ready: فحص تشخيصي شامل (قاعدة البيانات) للتشخيص اليدوي.

مش للمراقبة الدورية: /health هو الخفيف اللي بيتنادى كل 5 دقائق.
"""
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_ready_reports_database_up():
    res = client.get("/ready")
    assert res.status_code == 200
    assert res.json() == {"status": "ok", "db": True}


def test_ready_is_503_when_the_database_fails(monkeypatch):
    from app.models import base

    class _Broken:
        def connect(self):
            raise RuntimeError("db down")

    monkeypatch.setattr(base, "engine", _Broken())
    res = client.get("/ready")
    assert res.status_code == 503
    assert res.json() == {"status": "unavailable", "db": False}
