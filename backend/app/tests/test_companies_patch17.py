"""البند 17 — إنشاء شركة سريع وعدة شركات لكل حساب.

يتحقق من:
  * المالك يقدر ينشئ 5 شركات كحد أقصى، والسادسة تُرفض برسالة عربية (422).
  * الحد على شركات المالك فقط — حساب تاني ما يتأثرش.
  * قائمة «شركاتي» بترجع الدور (role) عشان الشاشة تعرف عدد شركات المالك.
  * اسم الشركة الفاضي أو المسافات فقط يُرفض (400).
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.models.base import Base, engine

client = TestClient(app)


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


def _register(phone: str, name: str = "مستخدم") -> dict:
    res = client.post(
        "/auth/register",
        params={"full_name": name, "phone": phone,
                "email": f"{phone}@example.com", "password": "secret123"},
    )
    assert res.status_code == 200, res.text
    return {"Authorization": f"Bearer {res.json()['access_token']}"}


def _create(headers: dict, name: str):
    return client.post("/companies", params={"name": name}, headers=headers)


def test_owner_can_create_five_companies_and_sixth_is_rejected():
    headers = _register("01000000017")
    for i in range(5):
        res = _create(headers, f"شركة {i + 1}")
        assert res.status_code == 200, res.text

    sixth = _create(headers, "شركة 6")
    assert sixth.status_code == 422
    detail = sixth.json()["detail"]
    assert "وصلت للحد الأقصى" in detail
    assert "5" in detail
    # ما اتضافتش شركة سادسة.
    assert len(client.get("/companies", headers=headers).json()) == 5


def test_limit_is_per_owner_and_does_not_block_other_accounts():
    first = _register("01000000018")
    for i in range(5):
        assert _create(first, f"شركة أ{i + 1}").status_code == 200

    second = _register("01000000019")
    assert _create(second, "شركة ب1").status_code == 200


def test_list_my_companies_returns_role():
    headers = _register("01000000020")
    created = _create(headers, "شركة الدور")
    assert created.status_code == 200
    cid = created.json()["id"]

    rows = client.get("/companies", headers=headers).json()
    assert rows == [{"id": cid, "name": "شركة الدور", "role": "owner"}]


def test_blank_company_name_is_rejected():
    headers = _register("01000000021")
    res = client.post("/companies", params={"name": "   "}, headers=headers)
    assert res.status_code == 400
    assert "اسم الشركة مطلوب" in res.json()["detail"]
