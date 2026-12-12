"""البند 19: حقول لوحة التحكم — أفضل الأصناف مبيعًا والأصناف تحت حد الطلب."""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import json
from datetime import date, timedelta

from fastapi.testclient import TestClient

from app.models.base import Base, engine
from app.main import app

client = TestClient(app)


def _setup_company(phone: str = "01000000199", name: str = "شركة اللوحة"):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مستخدم", "phone": phone,
                                          "email": f"{phone}@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={"username": phone, "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    company_id = client.post("/companies", params={"name": name}, headers=headers).json()["id"]
    return headers, company_id


def _product(headers, cid, name, purchase="10", selling="20", minimum="0") -> int:
    res = client.post(
        f"/companies/{cid}/products",
        params={"name": name, "purchase_price": purchase, "selling_price": selling,
                "minimum_stock": minimum},
        headers=headers,
    )
    assert res.status_code == 200, res.text
    return res.json()["id"]


def _stock(headers, cid, product_id, quantity=10):
    items = [{"product_id": product_id, "quantity": quantity, "unit_price": 10}]
    res = client.post(
        f"/companies/{cid}/operations/purchase",
        params={"amount": str(quantity * 10), "is_credit": "false", "method": "cash",
                "items_json": json.dumps(items)},
        headers=headers,
    )
    assert res.status_code == 200, res.text


def _sale(headers, cid, product_id, quantity, unit_price):
    items = [{"product_id": product_id, "quantity": quantity, "unit_price": unit_price}]
    res = client.post(
        f"/companies/{cid}/operations/sale",
        params={"amount": str(quantity * unit_price), "is_credit": "false",
                "items_json": json.dumps(items)},
        headers=headers,
    )
    assert res.status_code == 200, res.text


def test_top_selling_products_are_sorted_by_value():
    headers, cid = _setup_company()
    small = _product(headers, cid, "صنف قليل")
    big = _product(headers, cid, "صنف كثير")
    _stock(headers, cid, small)
    _stock(headers, cid, big)
    _sale(headers, cid, small, 1, 20)     # 20
    _sale(headers, cid, big, 3, 20)       # 60

    data = client.get(f"/companies/{cid}/dashboard", headers=headers).json()
    top = data["أفضل_الأصناف"]
    assert [row["name"] for row in top] == ["صنف كثير", "صنف قليل"], top
    assert top[0]["quantity"] == "3.000"
    assert top[0]["total"] == "60.00"
    assert top[1]["total"] == "20.00"


def test_top_selling_products_respect_the_period():
    headers, cid = _setup_company()
    product = _product(headers, cid, "صنف الشهر")
    _stock(headers, cid, product)
    _sale(headers, cid, product, 2, 20)

    # الفترة الافتراضية (هذا الشهر) تحتوي البيع.
    data = client.get(f"/companies/{cid}/dashboard", headers=headers).json()
    assert [row["name"] for row in data["أفضل_الأصناف"]] == ["صنف الشهر"]

    # فترة تبدأ غدًا لا تحتويه.
    tomorrow = date.today() + timedelta(days=1)
    data = client.get(
        f"/companies/{cid}/dashboard", params={"start": tomorrow.isoformat()}, headers=headers
    ).json()
    assert data["أفضل_الأصناف"] == []


def test_low_stock_lists_only_products_at_or_below_minimum():
    headers, cid = _setup_company()
    _product(headers, cid, "صنف تحت الحد", minimum="5")          # 0 ≤ 5
    _stock(headers, cid, _product(headers, cid, "صنف متوفر", minimum="2"), 10)
    _product(headers, cid, "صنف بلا حد", minimum="0")            # لا تنبيه

    low = client.get(f"/companies/{cid}/dashboard", headers=headers).json()["أصناف_تحت_الحد"]
    assert low["count"] == 1, low
    assert [row["name"] for row in low["items"]] == ["صنف تحت الحد"]
    assert low["items"][0]["current_stock"] == "0.000"
    assert low["items"][0]["minimum_stock"] == "5.000"


def test_dashboard_new_fields_are_isolated_per_company():
    headers, cid = _setup_company()
    product = _product(headers, cid, "صنف شركة أ", minimum="1")
    _stock(headers, cid, product)
    _sale(headers, cid, product, 2, 20)

    other_headers, other_id = _setup_company(phone="01000000198", name="شركة ب")
    data = client.get(f"/companies/{other_id}/dashboard", headers=other_headers).json()
    assert data["أفضل_الأصناف"] == []
    assert data["أصناف_تحت_الحد"] == {"count": 0, "items": []}
