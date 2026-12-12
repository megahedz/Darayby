"""البند 16 — الأرصدة الافتتاحية الموحدة، رأس المال التلقائي، والأصول المتعددة.

يتحقق من:
  * رأس المال التلقائي = صافي الأصول، والخسارة الصافية على الأرباح المرحّلة.
  * الفرق اليدوي يُرحَّل على الأرباح المرحّلة عند الطلب، ويُرفض بدون الطلب.
  * القيد الافتتاحي يحترم قفل الفترة، ويظهر في GET /opening-balances.
  * سجل أصول متعدد بالفئات: شراء بقيد، أصل افتتاحي بدون قيد، وإهلاك بالقسط
    الثابت يتوقف عند استنفاد القيمة القابلة للإهلاك.
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from datetime import date
from decimal import Decimal as D

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient
from sqlalchemy.orm import Session

from app.accounting.erp_chart import account_by_role, seed_erp_chart
from app.accounting.erp_reports import role_balance
from app.accounting.fixed_assets import (
    FixedAssetError, create_asset, depreciate_asset, monthly_depreciation,
)
from app.main import get_opening_balances, post_opening_balances, app
from app.models import Company
from app.models.base import Base, engine, SessionLocal
from app.models.journal import JournalEntry
from app.models.operations import FinancialYear


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session: Session = SessionLocal()
    yield session
    session.close()


@pytest.fixture()
def company(db):
    c = Company(name="شركة الأرصدة", currency="EGP")
    db.add(c)
    db.flush()
    seed_erp_chart(db, c.id)
    db.commit()
    return c


# ------------------------------------------------------------ opening balances
def test_auto_capital_is_net_assets(db, company):
    res = post_opening_balances(
        company_id=company.id, cash=D("10000"), bank=D("5000"),
        customers=D("3000"), inventory=D("2000"), suppliers=D("4000"),
        capital_auto=True, entry_date=date(2026, 12, 1), record=None, db=db,
    )
    assert res["owner_capital"] == "16000.00"
    assert res["retained_difference"] == "0.00"
    assert res["total"] == "20000.00"
    assert role_balance(db, company.id, "OWNER_CAPITAL") == D("16000.00")

    status = get_opening_balances(company.id, db)
    assert status["posted"] is True
    assert status["total"] == "20000.00"
    assert status["entry_date"] == "2026-12-01"


def test_auto_capital_shortfall_goes_to_retained_earnings(db, company):
    res = post_opening_balances(
        company_id=company.id, cash=D("1000"), suppliers=D("3000"),
        capital_auto=True, entry_date=date(2026, 12, 1), record=None, db=db,
    )
    # صافي الأصول سالب: خسارة مرحّلة 2000 مدين، مفيش رأس مال.
    assert res["owner_capital"] == "0.00"
    assert res["retained_difference"] == "-2000.00"
    assert role_balance(db, company.id, "OWNER_CAPITAL") == D("0")
    assert role_balance(db, company.id, "RETAINED_EARNINGS") == D("-2000.00")


def test_manual_difference_needs_the_retained_flag(db, company):
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, cash=D("5000"), capital=D("3000"),
            entry_date=date(2026, 12, 1), record=None, db=db,
        )
    assert err.value.status_code == 400
    assert db.query(JournalEntry).count() == 0

    res = post_opening_balances(
        company_id=company.id, cash=D("5000"), capital=D("3000"),
        post_difference_to_retained=True,
        entry_date=date(2026, 12, 1), record=None, db=db,
    )
    assert res["owner_capital"] == "3000.00"
    assert res["retained_difference"] == "2000.00"
    assert role_balance(db, company.id, "RETAINED_EARNINGS") == D("2000.00")


def test_opening_fixed_assets_reject_a_non_asset_account(db, company):
    cash_code = account_by_role(db, company.id, "CASH").code
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, fixed_assets=D("5000"),
            fixed_assets_account=cash_code, capital=D("5000"),
            entry_date=date(2026, 12, 1), record=None, db=db,
        )
    assert err.value.status_code == 400
    assert "حساب أصل" in str(err.value.detail)
    assert db.query(JournalEntry).count() == 0


def test_opening_fixed_assets_accept_an_asset_role_account(db, company):
    fa_code = account_by_role(db, company.id, "FA_MACHINERY").code
    res = post_opening_balances(
        company_id=company.id, cash=D("2000"), fixed_assets=D("5000"),
        fixed_assets_account=fa_code, capital_auto=True,
        entry_date=date(2026, 12, 1), record=None, db=db,
    )
    assert res["owner_capital"] == "7000.00"
    assert role_balance(db, company.id, "FA_MACHINERY") == D("5000.00")


def test_opening_balance_respects_a_closed_period(db, company):
    db.add(FinancialYear(
        company_id=company.id, name="2026",
        start_date=date(2026, 1, 1), end_date=date(2026, 12, 31), is_closed=True,
    ))
    db.commit()
    with pytest.raises(HTTPException) as err:
        post_opening_balances(
            company_id=company.id, cash=D("1000"), capital_auto=True,
            entry_date=date(2026, 6, 1), record=None, db=db,
        )
    assert err.value.status_code == 400
    assert "مقفولة" in str(err.value.detail)


def test_opening_balances_are_posted_once(db, company):
    post_opening_balances(company_id=company.id, cash=D("1000"), capital_auto=True,
                          entry_date=date(2026, 12, 1), record=None, db=db)
    with pytest.raises(HTTPException) as err:
        post_opening_balances(company_id=company.id, cash=D("1"), capital_auto=True,
                              entry_date=date(2026, 12, 2), record=None, db=db)
    assert err.value.status_code == 400


# ---------------------------------------------------------------- fixed assets
def test_asset_purchase_posts_entry_and_depreciates(db, company):
    asset = create_asset(
        db, company_id=company.id, name="ثلاجة عرض", cost=D("12000"),
        acquisition_date=date(2026, 12, 1), category="FA_MACHINERY",
        source="cash", useful_life_years=5, salvage_value=D("2000"),
    )
    db.commit()
    assert asset.journal_entry_id is not None
    assert role_balance(db, company.id, "FA_MACHINERY") == D("12000.00")
    assert role_balance(db, company.id, "CASH") == D("-12000.00")

    # (12000 − 2000) ÷ 60 شهر = 166.67
    assert monthly_depreciation(asset) == D("166.67")
    entry, amount = depreciate_asset(db, company_id=company.id, asset=asset,
                                     months=1, entry_date=date(2026, 12, 31))
    db.commit()
    assert amount == D("166.67")
    assert entry.reference_type == "depreciation"
    assert role_balance(db, company.id, "DEPR_EXPENSE") == D("166.67")
    assert role_balance(db, company.id, "ACCDEP_MACHINERY") == D("166.67")
    assert D(str(asset.accumulated_depreciation)) == D("166.67")

    # آخر قيد لا يتجاوز المتبقي: طلب 1000 شهر يهلّك الباقي فقط.
    _, last = depreciate_asset(db, company_id=company.id, asset=asset,
                               months=1000, entry_date=date(2027, 1, 31))
    db.commit()
    assert last == D("9833.33")
    assert D(str(asset.accumulated_depreciation)) == D("10000.00")
    with pytest.raises(FixedAssetError):
        depreciate_asset(db, company_id=company.id, asset=asset, months=1)


def test_land_is_registered_but_never_depreciated(db, company):
    asset = create_asset(
        db, company_id=company.id, name="أرض المصنع", cost=D("500000"),
        acquisition_date=date(2026, 12, 1), category="FA_LAND", source="bank",
    )
    db.commit()
    assert asset.useful_life_years is None
    assert monthly_depreciation(asset) == D("0.00")
    with pytest.raises(FixedAssetError):
        depreciate_asset(db, company_id=company.id, asset=asset, months=1)


def test_opening_asset_has_no_new_entry(db, company):
    asset = create_asset(
        db, company_id=company.id, name="أثاث قديم", cost=D("8000"),
        acquisition_date=date(2026, 1, 1), category="FA_FURNITURE",
        useful_life_years=8, is_opening=True,
    )
    db.commit()
    assert asset.journal_entry_id is None
    assert asset.is_opening is True
    assert db.query(JournalEntry).count() == 0


def test_asset_validation_rejects_bad_input(db, company):
    with pytest.raises(FixedAssetError):
        create_asset(db, company_id=company.id, name="", cost=D("100"),
                    acquisition_date=date(2026, 12, 1))
    with pytest.raises(FixedAssetError):   # فئة غير معروفة
        create_asset(db, company_id=company.id, name="حاجة", cost=D("100"),
                    acquisition_date=date(2026, 12, 1), category="FA_WHATEVER")
    with pytest.raises(FixedAssetError):   # عمر ناقص لأصل يُستهلك
        create_asset(db, company_id=company.id, name="حاجة", cost=D("100"),
                    acquisition_date=date(2026, 12, 1))


def test_http_round_trip_for_assets_and_opening_status(db, company):
    client = TestClient(app)
    client.post("/auth/register", params={
        "full_name": "مالك", "phone": "01000000098",
        "email": "owner98@example.com", "password": "secret123"})
    token = client.post("/auth/login", data={
        "username": "01000000098", "password": "secret123"}).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة الأصول"},
                      headers=headers).json()["id"]

    status = client.get(f"/companies/{cid}/opening-balances", headers=headers)
    assert status.status_code == 200, status.text
    assert status.json()["posted"] is False

    posted = client.post(f"/companies/{cid}/opening-balances", params={
        "cash": "10000", "inventory": "5000", "capital_auto": "true"},
        headers=headers)
    assert posted.status_code == 200, posted.text
    assert posted.json()["owner_capital"] == "15000.00"

    asset = client.post(f"/companies/{cid}/fixed-assets", params={
        "name": "عربية نقل", "cost": "96000", "category": "FA_VEHICLES",
        "source": "bank", "useful_life_years": "4", "salvage_value": "0"},
        headers=headers)
    assert asset.status_code == 200, asset.text
    body = asset.json()
    assert body["category_label"] == "وسائل نقل وانتقال"
    assert body["monthly_depreciation"] == "2000.00"

    rows = client.get(f"/companies/{cid}/fixed-assets", headers=headers).json()
    assert len(rows) == 1
    assert rows[0]["book_value"] == "96000.00"

    dep = client.post(f"/companies/{cid}/fixed-assets/{body['id']}/depreciate",
                      params={"months": "2"}, headers=headers)
    assert dep.status_code == 200, dep.text
    assert dep.json()["amount"] == "4000.00"
    assert dep.json()["asset"]["accumulated_depreciation"] == "4000.00"

    # أصل شركة تانية غير مرئي ولا قابل للإهلاك من هنا.
    missing = client.post(f"/companies/{cid}/fixed-assets/9999/depreciate",
                          params={"months": "1"}, headers=headers)
    assert missing.status_code == 404
