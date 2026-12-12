"""ترابط إعدادات الضرائب في /settings — تركيبات مسموحة وممنوعة.

القواعد بتتفحص على الـ API نفسه، مش في الواجهة بس: أي تركيبة متعارضة
ترجع 422 برسالة عربية، والتفعيل التلقائي (التسهيلات → ربع سنوي، ونموذج 8
→ إيقاف الخصم وقفل الدفعات) بيتم على السيرفر.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from fastapi.testclient import TestClient

from app.models.base import Base, engine
from app.main import app

client = TestClient(app)

PHONE = "01000000077"


def _setup(registered: bool = True) -> tuple[dict, int]:
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    client.post("/auth/register", params={
        "full_name": "مالك الإعدادات", "phone": PHONE,
        "email": "settingsrules@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": PHONE, "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة الإعدادات"},
                      headers=headers).json()["id"]
    if not registered:
        response = _update(headers, cid, vat_registered="false")
        assert response.status_code == 200, response.text
    return headers, cid


def _update(headers: dict, cid: int, **params):
    return client.post(f"/companies/{cid}/settings", params=params,
                       headers=headers)


# ---------------------------------------------------------------- التسجيل
def test_unregistered_company_has_no_quarterly_and_registration_turns_vat_on():
    headers, cid = _setup(registered=False)
    settings = client.get(f"/companies/{cid}/settings", headers=headers).json()
    assert settings["vat_registered"] is False
    assert settings["vat_enabled"] is False
    assert settings["vat_filing_frequency"] == "monthly"

    # الربع سنوي لشركة غير مسجلة مرفوض على مستوى الـ API.
    denied = _update(headers, cid, vat_filing_frequency="quarterly")
    assert denied.status_code == 422
    assert "المسجلة" in denied.json()["detail"]

    # التسجيل بيفعّل ض.ق.م تلقائيًا.
    registered = _update(headers, cid, vat_registered="true")
    assert registered.status_code == 200, registered.text
    body = registered.json()
    assert body["vat_registered"] is True
    assert body["vat_enabled"] is True

    quarterly = _update(headers, cid, vat_filing_frequency="quarterly")
    assert quarterly.status_code == 200, quarterly.text
    assert quarterly.json()["vat_filing_frequency"] == "quarterly"


# ----------------------------------------------------------- التسهيلات
def test_enabling_facilitation_sets_quarterly_for_registered_company():
    headers, cid = _setup()
    response = _update(headers, cid, income_tax_amendments_2025="true")
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["income_tax_amendments_2025"] is True
    assert body["vat_filing_frequency"] == "quarterly"

    # المستخدم يقدر يرجّع الشهري يدويًا بعد كده.
    manual = _update(headers, cid, vat_filing_frequency="monthly")
    assert manual.status_code == 200, manual.text
    assert manual.json()["vat_filing_frequency"] == "monthly"


def test_facilitation_keeps_quarterly_monthly_when_company_unregistered():
    headers, cid = _setup(registered=False)
    response = _update(headers, cid, income_tax_amendments_2025="true")
    assert response.status_code == 200, response.text
    assert response.json()["vat_filing_frequency"] == "monthly"


# ------------------------------------------------------------- نموذج 8
def test_form8_stops_withholding_and_locks_advance_regime():
    headers, cid = _setup()
    enabled = _update(headers, cid, income_tax_amendments_2025="true",
                      withholding_enabled="true")
    assert enabled.status_code == 200, enabled.text
    assert enabled.json()["withholding_enabled"] is True

    form8 = _update(headers, cid, facilitation_form8_obtained="true")
    assert form8.status_code == 200, form8.text
    body = form8.json()
    assert body["facilitation_form8_obtained"] is True
    # فلاج الخصم العام بيفضل شغال: سداد الموردين بيفضل بيخصم عادي.
    assert body["withholding_enabled"] is True
    assert body["advance_payments_regime"] is False
    # المبيعات موقوفة، والمشتريات بتخصم عادي.
    assert body["withholding_allowed"] is False
    assert body["withholding_allowed_sales"] is False
    assert body["withholding_allowed_purchases"] is True

    # نظام الدفعات مقفول نهائيًا بعد نموذج 8.
    denied = _update(headers, cid, advance_payments_regime="true")
    assert denied.status_code == 422
    assert "نموذج 8" in denied.json()["detail"]


def test_form8_without_facilitation_subscription_is_rejected():
    headers, cid = _setup()
    denied = _update(headers, cid, facilitation_form8_obtained="true")
    assert denied.status_code == 422
    assert "التسهيلات" in denied.json()["detail"]


def test_form8_with_withholding_stays_on_for_purchases_only():
    headers, cid = _setup()
    response = _update(headers, cid, income_tax_amendments_2025="true",
                       facilitation_form8_obtained="true",
                       withholding_enabled="true")
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["withholding_enabled"] is True
    assert body["withholding_allowed_sales"] is False
    assert body["withholding_allowed_purchases"] is True


# ------------------------------------------------------- نظام الدفعات
def test_advance_regime_and_facilitation_conflict_in_both_directions():
    headers, cid = _setup()
    advance = _update(headers, cid, advance_payments_regime="true")
    assert advance.status_code == 200, advance.text

    denied = _update(headers, cid, income_tax_amendments_2025="true")
    assert denied.status_code == 422
    assert "التسهيلات" in denied.json()["detail"]

    # العكس: التسهيلات شغالة → الدفعات مرفوضة.
    assert _update(headers, cid, advance_payments_regime="false").status_code == 200
    assert _update(headers, cid, income_tax_amendments_2025="true").status_code == 200
    denied = _update(headers, cid, advance_payments_regime="true")
    assert denied.status_code == 422
    assert "التسهيلات" in denied.json()["detail"]


def test_quarterly_company_sees_quarter_cards_instead_of_monthly():
    from app.accounting.tax_returns import returns_status
    from app.models.base import SessionLocal

    headers, cid = _setup()
    assert _update(headers, cid,
                   income_tax_amendments_2025="true").status_code == 200
    with SessionLocal() as db:
        cards = {c["return_key"]: c for c in returns_status(db, cid, "2026-05")}
    # ض.ق.م بقى للربع، والنموذج 41 والمرتبات شهريين.
    assert cards["vat-sales"]["period"] == "2026-Q2"
    assert cards["vat-purchases"]["period"] == "2026-Q2"
    assert "ربع سنوي" in cards["vat-sales"]["label"]
    assert cards["wht-41"]["period"] == "2026-05"
    assert cards["payroll"]["period"] == "2026-05"


# ------------------------------------------------------- إلغاء التفعيل
def test_disabling_facilitation_keeps_previous_data():
    headers, cid = _setup()
    assert _update(
        headers, cid, income_tax_amendments_2025="true",
        facilitation_form8_obtained="true", facilitation_form8_no="8-2026",
        facilitation_form8_date="2026-01-31",
    ).status_code == 200

    off = _update(headers, cid, income_tax_amendments_2025="false")
    assert off.status_code == 200, off.text
    body = off.json()
    assert body["income_tax_amendments_2025"] is False
    assert body["facilitation_form8_obtained"] is False
    # الرقم والتاريخ والاختيار اليدوي للدورية ما بيتمسحوش.
    assert body["facilitation_form8_no"] == "8-2026"
    assert body["facilitation_form8_date"] == "2026-01-31"
    assert body["vat_filing_frequency"] == "quarterly"
