"""بيانات إضافية للعملاء/الموردين (عنوان، بلد، رقم ضريبي) وتعريف البنوك —
نفس عقد تعريف العملاء والموردين، عبر HTTP حقيقي."""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from fastapi.testclient import TestClient

from app.models.base import Base, engine
from app.main import app

client = TestClient(app)


def _setup_company():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={"full_name": "مستخدم", "phone": "01000000790",
                                          "email": "u790@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={"username": "01000000790", "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    company_id = client.post("/companies", params={"name": "شركة البيانات"}, headers=headers).json()["id"]
    return headers, company_id


def test_customer_and_supplier_extra_fields_round_trip():
    headers, cid = _setup_company()
    extra = {
        "phone": "01000000000",
        "address": "12 شارع التحرير، الدقي",
        "country": "مصر",
        "tax_id": "512345678",
        "notes": "عميل جملة",
    }
    created = client.post(f"/companies/{cid}/customers",
                          params={"name": "شركة العميل", **extra}, headers=headers)
    assert created.status_code == 200, created.text
    customer = client.get(f"/companies/{cid}/customers", headers=headers).json()[0]
    for key, value in extra.items():
        assert customer[key] == value, (key, customer)

    supplier = client.post(f"/companies/{cid}/suppliers",
                           params={"name": "شركة المورد", **extra}, headers=headers)
    assert supplier.status_code == 200, supplier.text
    row = client.get(f"/companies/{cid}/suppliers", headers=headers).json()[0]
    for key, value in extra.items():
        assert row[key] == value, (key, row)


def test_bank_account_definition_like_parties():
    headers, cid = _setup_company()
    created = client.post(f"/companies/{cid}/bank-accounts", params={
        "name": "البنك الأهلي المصري",
        "account_number": "1234567890",
        "iban": "EG380019000500000000263180002",
        "branch": "فرع الدقي",
        "notes": "حساب المرتبات",
    }, headers=headers)
    assert created.status_code == 200, created.text
    banks = client.get(f"/companies/{cid}/bank-accounts", headers=headers).json()
    assert len(banks) == 1
    bank = banks[0]
    assert bank["name"] == "البنك الأهلي المصري"
    assert bank["account_number"] == "1234567890"
    assert bank["iban"] == "EG380019000500000000263180002"
    assert bank["branch"] == "فرع الدقي"
    assert bank["notes"] == "حساب المرتبات"
