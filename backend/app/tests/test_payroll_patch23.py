"""Patch 23: تأمينات يدوية لكل موظف + بنود المرتبات القياسية + إقرار الأجور.

يغطي:
  * تعويض يدوي لحصة العامل في التأمينات (يظهر في السطر، ويدخل وعاء الضريبة
    كما هو، وحصة صاحب العمل تُشتق منه).
  * بنود الساعات: ساعات عمل إضافي (+35% — قانون العمل 14/2025 م.121) وساعات
    يوم عطلة رسمية (+200% — م.129)، وأجر الساعة = الأجر الثابت ÷ 240.
  * بنود الساعات مش بتتوزّع على أيام الشهر (بتتدفع عن ساعات عملت فعلًا).
  * قائمة البنود القياسية من الـAPI (مصدر واحد للواجهة).
  * تصدير إقرار الأجور CSV: صف الأكواد + الأعمدة المحسوبة (W, BC, BF, BO, BP,
    BQ, BR, BU, BV).
"""
import os
os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

import csv
import io
import json
from datetime import date
from decimal import Decimal

from fastapi.testclient import TestClient

from app.models.base import Base, engine, SessionLocal
from app.main import app
from app.models import Company
from app.models.company import CompanyUser
from app.models.payroll import Employee, EmployeeSalaryComponent, PayrollLine
from app.accounting.payroll import (
    calc_line, get_settings, hourly_wage, refresh_hour_items,
)
from app.accounting.tax_returns import seed_lookups
from app.accounting.tax_exports import build_return_csv

client = TestClient(app)
CURRENT = date.today().strftime("%Y-%m")
YEAR = date.today().year


def _fresh():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    return SessionLocal()


def _company(db, name="شركة اختبار"):
    company = Company(name=name)
    db.add(company)
    db.flush()
    return company


def _employee(db, company_id, **kwargs):
    defaults = dict(company_id=company_id, full_name="موظف تجربة",
                    nationality_code="01", national_id="29001010101234",
                    tax_treatment_code="01", uhi_status="02", insurance_no="123456")
    defaults.update(kwargs)
    emp = Employee(**defaults)
    db.add(emp)
    db.flush()
    return emp


def _fixed(amount: str, column: str = "AB", **flags):
    row = {"name_ar": "أجر أساسي", "kind": "earning", "amount": Decimal(amount),
           "taxable": True, "insurable": True, "column_code": column,
           "calc_kind": "fixed", "hours": 0}
    row.update(flags)
    return row


def _hour_item(kind: str, hours: str, amount: str = "0"):
    return {"name_ar": "ساعات", "kind": "earning", "amount": Decimal(amount),
            "taxable": True, "insurable": True, "column_code": "AC",
            "calc_kind": kind, "hours": Decimal(hours)}


# ------------------------------------------------------- أجر الساعة والبنود
def test_hourly_wage_is_monthly_fixed_wage_over_240():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        items = [_fixed("12000"), _hour_item("overtime", "10")]
        assert hourly_wage(items, settings) == Decimal("50")


def test_overtime_hours_get_the_law_121_premium():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id)
        items = [_fixed("12000"), _hour_item("overtime", "10")]
        calc = calc_line(settings, employee=emp, items=items)
        # 10 ساعات × 50 جنيه × 1.35 = 675
        assert calc["gross"] == Decimal("12675.00")
        assert calc["insurable_wage"] == Decimal("12675.00")


def test_official_holiday_hours_are_three_times_the_hour():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id)
        items = [_fixed("12000"), _hour_item("holiday", "8")]
        calc = calc_line(settings, employee=emp, items=items)
        # 8 ساعات × 50 × (1 + 200%) = 1,200
        assert calc["gross"] == Decimal("13200.00")


def test_hour_components_are_not_prorated_by_days_worked():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id)
        items = [_fixed("12000"), _hour_item("overtime", "10")]
        calc = calc_line(settings, employee=emp, items=items, days_worked=15)
        # 6,000 (نصف الشهر) + 675 (الساعات كاملة)
        assert calc["gross"] == Decimal("6675.00")


def test_premiums_come_from_the_year_settings():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        settings.overtime_day_premium = Decimal("50")
        settings.holiday_premium = Decimal("100")
        emp = _employee(db, company.id)
        calc = calc_line(settings, employee=emp,
                         items=[_fixed("12000"), _hour_item("overtime", "10")])
        assert calc["gross"] == Decimal("12750.00")   # 10 × 50 × 1.5
        calc = calc_line(settings, employee=emp,
                         items=[_fixed("12000"), _hour_item("holiday", "8")])
        assert calc["gross"] == Decimal("12800.00")   # 8 × 50 × 2


# ------------------------------------------------------- التأمينات اليدوية
def test_manual_insurance_overrides_the_computed_share():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id, insurance_override=True,
                        insurance_override_amount=Decimal("500"))
        calc = calc_line(settings, employee=emp, items=[_fixed("20000")])
        assert calc["employee_si"] == Decimal("500.00")
        assert calc["si_source"] == "manual"
        # الأجر التأميني المشتق: 500 ÷ 11% = 4,545.45
        assert calc["insurable_wage"] == Decimal("4545.45")
        assert calc["employer_si"] == Decimal("852.27")
        # وعاء الضريبة = الاستحقاقات الخاضعة − الحصة اليدوية
        assert calc["taxable"] == Decimal("19500.00")


def test_manual_insurance_is_ignored_when_the_switch_is_off():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id, insurance_override=False,
                        insurance_override_amount=Decimal("500"))
        calc = calc_line(settings, employee=emp, items=[_fixed("20000")])
        assert calc["si_source"] == "computed"
        assert calc["employee_si"] == Decimal("1837.00")   # 16,700 × 11%


def test_manual_insurance_flows_into_the_run_line():
    db = _fresh()
    with db:
        company = _company(db)
        emp = _employee(db, company.id, insurance_override=True,
                        insurance_override_amount=Decimal("700"))
        db.add(EmployeeSalaryComponent(
            employee_id=emp.id, name_ar="أجر أساسي", kind="earning",
            column_code="AB", amount=Decimal("15000"), taxable=True,
            insurable=True, position=0))
        db.flush()
        from app.accounting.payroll import create_run
        run = create_run(db, company.id, CURRENT)
        db.flush()
        line = db.query(PayrollLine).filter(PayrollLine.run_id == run.id).one()
        assert line.employee_si == Decimal("700.00")
        assert line.net_pay == line.gross - Decimal("700.00") - line.tax
        breakdown = json.loads(line.breakdown)
        assert breakdown["si_source"] == "manual"


def test_hour_items_are_persisted_on_the_line():
    db = _fresh()
    with db:
        company = _company(db)
        settings = get_settings(db, company.id, YEAR)
        emp = _employee(db, company.id)
        db.add(EmployeeSalaryComponent(
            employee_id=emp.id, name_ar="أجر أساسي", kind="earning",
            column_code="AB", amount=Decimal("12000"), taxable=True,
            insurable=True, position=0))
        db.add(EmployeeSalaryComponent(
            employee_id=emp.id, name_ar="ساعات عمل إضافي", kind="earning",
            column_code="AC", amount=Decimal("0"), taxable=True,
            insurable=True, position=1, calc_kind="overtime", hours=Decimal("10")))
        db.flush()
        from app.accounting.payroll import create_run
        run = create_run(db, company.id, CURRENT)
        db.flush()
        line = db.query(PayrollLine).filter(PayrollLine.run_id == run.id).one()
        refresh_hour_items(line, settings)
        overtime = [i for i in line.items if i.calc_kind == "overtime"]
        assert overtime and overtime[0].amount == Decimal("675.00")
        assert line.gross == Decimal("12675.00")


# ------------------------------------------------------------------ الـAPI
def _auth(phone="01000000066"):
    client.post("/auth/register", params={"full_name": "مالك الاختبار",
                                          "phone": phone,
                                          "email": f"{phone}@example.com",
                                          "password": "secret123"})
    token = client.post("/auth/login",
                        data={"username": phone, "password": "secret123"}
                        ).json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    cid = client.post("/companies", params={"name": "شركة الاختبار"},
                      headers=headers).json()["id"]
    with SessionLocal() as db:
        seed_lookups(db)
        db.commit()
    return headers, cid


def test_presets_endpoint_returns_the_seven_components():
    _fresh()
    headers, cid = _auth()
    res = client.get(f"/companies/{cid}/payroll/components/presets", headers=headers)
    assert res.status_code == 200, res.text
    names = [c["name_ar"] for c in res.json()["components"]]
    assert names == ["مكافأة", "بدل مواصلات", "بدل وجبات", "بدل انتظام",
                     "بدل إجازة", "ساعات عمل إضافي", "ساعات يوم عطلة رسمية"]
    transport = res.json()["components"][1]
    assert transport["taxable"] is False and transport["insurable"] is False


def test_employee_api_keeps_the_override_and_the_hours():
    _fresh()
    headers, cid = _auth("01000000067")
    res = client.post(f"/companies/{cid}/employees", headers=headers, json={
        "full_name": "موظف يدوي", "nationality_code": "01",
        "national_id": "29001010101234", "insurance_override": True,
        "insurance_override_amount": "450",
        "components": [
            {"name_ar": "أجر أساسي", "kind": "earning", "column_code": "AB",
             "amount": "12000", "taxable": True, "insurable": True},
            {"name_ar": "ساعات عمل إضافي", "kind": "earning", "column_code": "AC",
             "amount": "0", "taxable": True, "insurable": True,
             "calc_kind": "overtime", "hours": "6"},
        ],
    })
    assert res.status_code == 200, res.text
    body = res.json()
    assert body["insurance_override"] is True
    assert Decimal(body["insurance_override_amount"]) == Decimal("450")
    overtime = [c for c in body["components"] if c["calc_kind"] == "overtime"][0]
    assert overtime["hours"] == "6.00"

    run = client.post(f"/companies/{cid}/payroll/runs", headers=headers,
                      params={"period": CURRENT})
    assert run.status_code == 200, run.text
    detail = client.get(f"/companies/{cid}/payroll/runs/{run.json()['id']}",
                        headers=headers).json()
    line = detail["lines"][0]
    assert line["employee_si"] == "450.00"
    assert line["insurance_manual"] is True
    assert line["gross"] == "12405.00"          # 12,000 + 6×50×1.35 = 405


def test_override_without_an_amount_is_rejected():
    _fresh()
    headers, cid = _auth("01000000068")
    res = client.post(f"/companies/{cid}/employees", headers=headers, json={
        "full_name": "بدون مبلغ", "nationality_code": "01",
        "national_id": "29001010101234", "insurance_override": True,
    })
    assert res.status_code == 400


# ------------------------------------------------------------ تصدير الإقرار
def _company_with_employee(phone: str, components: list[dict]) -> tuple[dict, int]:
    _fresh()
    headers, cid = _auth(phone)
    res = client.post(f"/companies/{cid}/employees", headers=headers, json={
        "full_name": "موظف إقرار", "nationality_code": "01",
        "national_id": "29001010101234", "components": components,
    })
    assert res.status_code == 200, res.text
    run = client.post(f"/companies/{cid}/payroll/runs", headers=headers,
                      params={"period": CURRENT})
    assert run.status_code == 200, run.text
    approved = client.post(
        f"/companies/{cid}/payroll/runs/{run.json()['id']}/approve", headers=headers)
    assert approved.status_code == 200, approved.text
    return headers, cid


def test_payroll_csv_has_the_eta_code_row_and_the_computed_block():
    _headers, cid = _company_with_employee("01000000069", [
        {"name_ar": "أجر أساسي", "kind": "earning", "column_code": "AB",
         "amount": "12000", "taxable": True, "insurable": True},
        {"name_ar": "بدل مواصلات", "kind": "earning", "column_code": None,
         "amount": "1000", "taxable": False, "insurable": False},
    ])
    with SessionLocal() as db:
        _name, content = build_return_csv(db, cid, CURRENT, "payroll",
                                          fill_computed=True)
        db.commit()

    text = content.decode("utf-8-sig")
    rows = list(csv.reader(io.StringIO(text)))
    assert rows[0][0] == "مسلسل"
    assert rows[1][:4] == ["EI005", "EI010", "EI015", "EI020"]
    assert len(rows[1]) == 98
    data = rows[2]
    col = {code: i for i, code in enumerate(rows[1])}

    def cell(code):
        return data[col[code]]

    assert cell("EI005") == "1"                  # A مسلسل
    assert cell("EI100") == "13000.00"           # V الأجر الشامل (12,000 + 1,000)
    assert cell("EI105") == "1000.00"            # W بدلات غير خاضعة تأمينيًا
    assert cell("EI110") == "12000.00"           # X الأجر التأميني
    assert cell("DTE160") == "12000.00"          # AB المرتب الأساسي
    assert cell("DTE295") == "13000.00"          # AZ إجمالي الاستحقاقات
    assert cell("DAE405") == "1320.00"           # BA حصة العامل = 12,000 × 11%
    assert cell("DAE410") == "0.00"              # BB التأمين الصحي
    assert cell("DAE415") == "1000.00"           # BC مبالغ معفاة بقوانين خاصة
    assert cell("DAE430") == "20000.00"          # BF الإعفاء الشخصي السنوي
    assert cell("DAE475") == "2320.00"           # BO إجمالي الاستقطاعات
    assert cell("TC505") == "10680.00"           # BP صافي الدخل (وعاء الفترة)
    assert cell("TC510") == "128160.00"          # BQ الوعاء السنوي = BP × 12
    assert Decimal(cell("TC515")) > 0            # BR الضريبة السنوية
    assert cell("TC515") == cell("TC530")        # BU = BR للعمالة الأصلية
    assert cell("CLD805") == "2250.00"           # CP حصة الشركة = 12,000 × 18.75%


def test_payroll_csv_tax_block_matches_the_line():
    _headers, cid = _company_with_employee("01000000070", [
        {"name_ar": "أجر أساسي", "kind": "earning", "column_code": "AB",
         "amount": "20000", "taxable": True, "insurable": True},
    ])
    with SessionLocal() as db:
        line = (db.query(PayrollLine)
                .filter(PayrollLine.run_id.isnot(None)).order_by(PayrollLine.id.desc())
                .first())
        _name, content = build_return_csv(db, cid, CURRENT, "payroll",
                                          fill_computed=True)
        db.commit()
        line_tax, line_net, line_taxable = line.tax, line.net_pay, line.taxable

    rows = list(csv.reader(io.StringIO(content.decode("utf-8-sig"))))
    idx = {code: i for i, code in enumerate(rows[1])}
    data = rows[2]
    assert data[idx["END705"]] == f"{line_tax:.2f}"       # BV الضريبة المحتسبة
    assert data[idx["TC565"]] == f"{line_net:.2f}"        # CC صافي الأجر النهائي
    assert data[idx["TC505"]] == f"{line_taxable:.2f}"    # BP وعاء الفترة
    assert data[idx["DAE405"]] == "1837.00"              # BA = 16,700 × 11%
    assert data[idx["CLD805"]] == "3131.25"              # CP = 16,700 × 18.75%
    assert data[idx["EI110"]] == "16700.00"              # X الحد الأقصى للأجر التأميني
