"""البند 18 — المخزون والباركود.

يتحقق من:
  * حفظ الباركود منضّفًا (مسافات الأطراف تُشال) وفريدًا داخل الشركة.
  * رفض باركود غير صالح أو مكرر برسالة عربية واضحة.
  * البحث بالاسم/الكود/الباركود، وفلتر «تحت حد الطلب».
  * جلب صنف بالباركود (200/404).
  * تعديل صنف: الأسعار وحد الطلب والباركود، مع منع التكرار ومسح الباركود.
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


def _register(phone: str) -> dict:
    res = client.post(
        "/auth/register",
        params={"full_name": "مستخدم", "phone": phone,
                "email": f"{phone}@example.com", "password": "secret123"},
    )
    assert res.status_code == 200, res.text
    return {"Authorization": f"Bearer {res.json()['access_token']}"}


def _company(headers: dict, name: str = "شركة المخزون") -> int:
    res = client.post("/companies", params={"name": name}, headers=headers)
    assert res.status_code == 200, res.text
    return res.json()["id"]


def _product(headers: dict, cid: int, **params):
    body = {"name": "صنف", **params}
    return client.post(f"/companies/{cid}/products", params=body, headers=headers)


def test_barcode_saved_trimmed_and_lookup_works():
    headers = _register("01000000031")
    cid = _company(headers)

    created = _product(headers, cid, name="شاي", barcode=" 6221031088421 ")
    assert created.status_code == 200, created.text

    rows = client.get(f"/companies/{cid}/products", headers=headers).json()
    assert rows[0]["barcode"] == "6221031088421"

    found = client.get(
        f"/companies/{cid}/products/by-barcode/6221031088421",
        headers=headers)
    assert found.status_code == 200
    assert found.json()["name"] == "شاي"

    missing = client.get(
        f"/companies/{cid}/products/by-barcode/9999999999999",
        headers=headers)
    assert missing.status_code == 404
    assert "لا يوجد صنف" in missing.json()["detail"]


def test_duplicate_barcode_in_same_company_is_rejected():
    headers = _register("01000000032")
    cid = _company(headers)
    assert _product(headers, cid, name="أول", barcode="ABC-100").status_code == 200

    second = _product(headers, cid, name="تاني", barcode="ABC-100")
    assert second.status_code == 409
    detail = second.json()["detail"]
    assert "مستخدم بالفعل" in detail
    assert "أول" in detail


def test_same_barcode_allowed_in_another_company():
    first = _register("01000000033")
    cid1 = _company(first)
    assert _product(first, cid1, name="صنف", barcode="5000").status_code == 200

    second = _register("01000000034")
    cid2 = _company(second, "شركة تانية")
    assert _product(second, cid2, name="صنف", barcode="5000").status_code == 200


def test_invalid_barcode_is_rejected():
    headers = _register("01000000035")
    cid = _company(headers)

    too_short = _product(headers, cid, name="قصير", barcode="12")
    assert too_short.status_code == 400
    assert "4" in too_short.json()["detail"]

    arabic = _product(headers, cid, name="عربي", barcode="باركود")
    assert arabic.status_code == 400


def test_search_and_low_stock_filter():
    headers = _register("01000000036")
    cid = _company(headers)
    assert _product(headers, cid, name="قهوة تركي", sku="COF-1",
                    barcode="700001", purchase_price="10",
                    selling_price="20", opening_stock_qty="5",
                    minimum_stock="2").status_code == 200
    assert _product(headers, cid, name="سكر", sku="SUG-1",
                    barcode="700002", purchase_price="5",
                    selling_price="8", opening_stock_qty="1",
                    minimum_stock="3").status_code == 200

    base = f"/companies/{cid}/products"
    by_name = client.get(f"{base}?q=قهوة", headers=headers).json()
    assert [p["name"] for p in by_name] == ["قهوة تركي"]

    by_sku = client.get(f"{base}?q=SUG", headers=headers).json()
    assert [p["name"] for p in by_sku] == ["سكر"]

    by_barcode = client.get(f"{base}?q=700001", headers=headers).json()
    assert [p["name"] for p in by_barcode] == ["قهوة تركي"]

    low = client.get(f"{base}?low_stock=true", headers=headers).json()
    assert [p["name"] for p in low] == ["سكر"]


def test_update_product_barcode_prices_minimum_and_clear():
    headers = _register("01000000037")
    cid = _company(headers)
    assert _product(headers, cid, name="صنف", barcode="1111").status_code == 200
    assert _product(headers, cid, name="تاني", barcode="2222").status_code == 200
    pid = client.get(f"/companies/{cid}/products", headers=headers).json()[0]["id"]

    res = client.patch(
        f"/companies/{cid}/products/{pid}",
        params={"barcode": "3333", "selling_price": "15",
                "minimum_stock": "4", "unit": "علبة"},
        headers=headers)
    assert res.status_code == 200, res.text
    body = res.json()
    assert body["barcode"] == "3333"
    assert body["selling_price"] == "15.00"
    assert body["minimum_stock"] == "4.000"
    assert body["unit"] == "علبة"

    duplicate = client.patch(
        f"/companies/{cid}/products/{pid}",
        params={"barcode": "2222"}, headers=headers)
    assert duplicate.status_code == 409

    cleared = client.patch(
        f"/companies/{cid}/products/{pid}",
        params={"barcode": ""}, headers=headers)
    assert cleared.status_code == 200
    assert cleared.json()["barcode"] is None
