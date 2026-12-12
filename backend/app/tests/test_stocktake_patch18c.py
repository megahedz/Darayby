"""البند 18-C: الجرد بالباركود، حركات المخزون، ومطابقة المخزون مع الأستاذ."""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import json

from fastapi.testclient import TestClient

from app.models.base import Base, engine
from app.main import app

client = TestClient(app)


def _setup_company(phone: str = "01000000299", name: str = "شركة الجرد"):
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مستخدم", "phone": phone,
                                          "email": f"{phone}@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={"username": phone, "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    company_id = client.post("/companies", params={"name": name}, headers=headers).json()["id"]
    return headers, company_id


def _product_with_stock(headers, cid, name="صنف الجرد", qty=10, cost=10, barcode="6221031000011"):
    res = client.post(
        f"/companies/{cid}/products",
        params={"name": name, "barcode": barcode, "purchase_price": str(cost),
                "selling_price": "15", "opening_stock_qty": str(qty)},
        headers=headers,
    )
    assert res.status_code == 200, res.text
    return res.json()["id"]


def _post_stocktake(headers, cid, rows):
    return client.post(
        f"/companies/{cid}/stocktake",
        params={"items_json": json.dumps(rows)},
        headers=headers,
    )


def _dash_cash(headers, cid):
    return client.get(f"/companies/{cid}/stock/reconciliation", headers=headers)


def test_reconciliation_matches_ledger_for_opening_stock():
    headers, cid = _setup_company()
    _product_with_stock(headers, cid, qty=10, cost=10)

    res = _dash_cash(headers, cid)
    assert res.status_code == 200, res.text
    data = res.json()
    assert data["ledger_value"] == "100.00"
    assert data["stock_value"] == "100.00"
    assert data["difference"] == "0.00"
    assert data["items"][0]["name"] == "صنف الجرد"


def test_stocktake_shortage_adjusts_stock_and_posts_loss():
    headers, cid = _setup_company()
    product_id = _product_with_stock(headers, cid, qty=10, cost=10)

    res = _post_stocktake(headers, cid, [{"product_id": product_id, "counted_qty": 8}])
    assert res.status_code == 200, res.text
    result = res.json()
    assert result["adjusted"] == 1
    assert result["loss_value"] == "20.00"
    assert result["gain_value"] == "0.00"

    products = client.get(f"/companies/{cid}/products", headers=headers).json()
    assert products[0]["current_stock"] == "8.000"

    rec = _dash_cash(headers, cid).json()
    assert rec["stock_value"] == "80.00"
    assert rec["ledger_value"] == "80.00"
    assert rec["difference"] == "0.00"


def test_stocktake_surplus_posts_gain():
    headers, cid = _setup_company()
    product_id = _product_with_stock(headers, cid, qty=10, cost=10)

    res = _post_stocktake(headers, cid, [{"product_id": product_id, "counted_qty": 13}])
    assert res.status_code == 200, res.text
    assert res.json()["gain_value"] == "30.00"

    rec = _dash_cash(headers, cid).json()
    assert rec["stock_value"] == "130.00"
    assert rec["ledger_value"] == "130.00"


def test_stocktake_unchanged_quantity_does_nothing():
    headers, cid = _setup_company()
    product_id = _product_with_stock(headers, cid, qty=5, cost=10)

    res = _post_stocktake(headers, cid, [{"product_id": product_id, "counted_qty": 5}])
    assert res.status_code == 200, res.text
    assert res.json()["adjusted"] == 0
    assert res.json()["unchanged"] == 1


def test_stocktake_rejects_unknown_product_and_negative_count():
    headers, cid = _setup_company()
    _product_with_stock(headers, cid)

    res = _post_stocktake(headers, cid, [{"product_id": 9999, "counted_qty": 3}])
    assert res.status_code == 400, res.text

    products = client.get(f"/companies/{cid}/products", headers=headers).json()
    res = _post_stocktake(headers, cid, [{"product_id": products[0]["id"], "counted_qty": -1}])
    assert res.status_code == 400, res.text


def test_stocktake_is_company_scoped():
    headers, cid = _setup_company()
    product_id = _product_with_stock(headers, cid)

    other_headers, other_cid = _setup_company(phone="01000000298", name="شركة تانية")
    res = _post_stocktake(other_headers, other_cid,
                          [{"product_id": product_id, "counted_qty": 1}])
    assert res.status_code == 400, res.text


def test_movements_report_lists_stocktake_and_opening():
    headers, cid = _setup_company()
    product_id = _product_with_stock(headers, cid, qty=10, cost=10)
    _post_stocktake(headers, cid, [{"product_id": product_id, "counted_qty": 7}])

    res = client.get(f"/companies/{cid}/reports/stock-movements", headers=headers)
    assert res.status_code == 200, res.text
    rows = res.json()["rows"]
    assert len(rows) >= 2
    assert {r["kind"] for r in rows} == {"adjustment"}
    assert all(r["name"] == "صنف الجرد" for r in rows)
    latest = rows[0]
    assert latest["quantity"] == "3.000"
    assert latest["value"] == "30.00"
    assert latest["kind_label"] == "تسوية جرد"
