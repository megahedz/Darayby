"""بنود المرتبات القياسية (Patch 23).

The owner asked for these components by name, so they live in one place the
API and the app both read, instead of being retyped in every screen:

    مكافأة، بدل مواصلات، بدل وجبات، بدل انتظام، بدل إجازة،
    ساعات عمل إضافي، ساعات يوم عطلة رسمية

`column_code` is the payroll-return column (tax_returns.PAYROLL_COLUMNS) the
amount belongs in. A non-taxable allowance gets `None` on purpose: the return
has no taxable column for it, so it is reported through the computed columns
BC (مبالغ معفاة بقوانين خاصة) and W (بدلات غير خاضعة تأمينيًا) instead.

The hour-based components follow the Labour Law in force — Law 14 of 2025
(Gazette 18 تابع, 3 May 2025; in force 1 September 2025), which replaced
Law 12 of 2003:

  * Article 121 — overtime is paid on top of the original hourly wage:
    "أجرا عن ساعات التشغيل الإضافية ... بحيث لا يقل عن الأجر الذى يستحقه
    العامل مضافا إليه (٣٥٪) عن ساعة العمل النهارية، و (٧٠٪) عن ساعة العمل
    الليلية تحسب على أساس أجر ساعة عمله الأصلية".
    So one extra daytime hour = hourly wage × 1.35 (the premium percentages
    are `PayrollSettings.overtime_day_premium` / `overtime_night_premium`).
  * Article 129 — work on an official holiday:
    "يستحق العامل فى هذه الحالة بالإضافة إلى أجره عن هذا اليوم مثلى هذا الأجر
    أو أن يمنح العامل يوما آخر عوضا عنه بناء على طلب كتابى من العامل".
    The wage for the day plus twice the day's wage, i.e. three times the day's
    wage (equivalently hourly × 3), or a substitute day off instead.
    `PayrollSettings.holiday_premium` holds the 200% extra.

The hourly wage is the employee's fixed monthly wage ÷ (work_days_per_month ×
work_hours_per_day) — 30 × 8 = 240 by default — because Article 121 says the
overtime rate is "على أساس أجر ساعة عمله الأصلية".

Insurance defaults follow Law 148 of 2019 Article 1 (item 8): allowances are
part of the insurable wage EXCEPT transport/travel, housing/clothing/car,
secondment and abroad-cost allowances. So بدل مواصلات is not insurable, and
the rest are.
"""
from __future__ import annotations

from typing import Optional


# calc_kind values used by the engine.
FIXED = "fixed"
OVERTIME = "overtime"
HOLIDAY = "holiday"

CALC_KINDS = (FIXED, OVERTIME, HOLIDAY)

CALC_KIND_LABELS = {
    FIXED: "مبلغ ثابت",
    OVERTIME: "ساعات إضافي (× أجر الساعة + علاوة)",
    HOLIDAY: "ساعات عطلة رسمية (× أجر الساعة + علاوة)",
}


COMPONENT_PRESETS: list[dict] = [
    {
        "key": "bonus",
        "name_ar": "مكافأة",
        "kind": "earning",
        "column_code": "AC",      # مكافات وحوافز/أجر إضافي/منح
        "taxable": True,
        "insurable": True,
        "calc_kind": FIXED,
        "note": "خاضعة للضريبة والتأمينات — عمود AC في الإقرار.",
    },
    {
        "key": "transport",
        "name_ar": "بدل مواصلات",
        "kind": "earning",
        "column_code": None,
        "taxable": False,
        "insurable": False,
        "calc_kind": FIXED,
        "note": (
            "غير خاضع للضريبة (قانون 91/2005 م.13 بند 5/ب: النقل الجماعي أو ما "
            "يقابله من تكلفة) وغير خاضع للتأمينات (قانون 148/2019 م.1 بند 8/7أ: "
            "بدل الانتقال). يُعرض في الإقرار عبر العمودين BC و W."
        ),
    },
    {
        "key": "meals",
        "name_ar": "بدل وجبات",
        "kind": "earning",
        "column_code": "AN",      # إضافات وبدلات اخرى خاضعة
        "taxable": True,
        "insurable": True,
        "calc_kind": FIXED,
        "note": (
            "الافتراضي خاضع للضريبة والتأمينات (عمود AN) لأن الإعفاء في م.13 "
            "بند 5/أ للوجبة العينية الجماعية، لا لبدل نقدي. عدّله لو الحالة عندك "
            "وجبة عينية فعلية."
        ),
    },
    {
        "key": "regularity",
        "name_ar": "بدل انتظام",
        "kind": "earning",
        "column_code": "AN",
        "taxable": True,
        "insurable": True,
        "calc_kind": FIXED,
        "note": "خاضع للضريبة والتأمينات — عمود AN.",
    },
    {
        "key": "leave",
        "name_ar": "بدل إجازة",
        "kind": "earning",
        "column_code": "AK",      # المقابل النقدى لرصيد الاجازات أثناء الخدمة
        "taxable": True,
        "insurable": True,
        "calc_kind": FIXED,
        "note": "مقابل نقدي لرصيد الإجازات — خاضع، عمود AK.",
    },
    {
        "key": "overtime",
        "name_ar": "ساعات عمل إضافي",
        "kind": "earning",
        "column_code": "AC",      # أجر إضافي
        "taxable": True,
        "insurable": True,
        "calc_kind": OVERTIME,
        "note": (
            "قانون العمل 14/2025 م.121: ساعة إضافية نهارًا = أجر الساعة + 35%، "
            "وليلًا + 70%."
        ),
    },
    {
        "key": "holiday",
        "name_ar": "ساعات يوم عطلة رسمية",
        "kind": "earning",
        "column_code": "AC",
        "taxable": True,
        "insurable": True,
        "calc_kind": HOLIDAY,
        "note": (
            "قانون العمل 14/2025 م.129: بالإضافة لأجر اليوم مِثْلا هذا الأجر "
            "(٣ أضعاف أجر اليوم)، أو يوم بديل بطلب كتابي من العامل."
        ),
    },
]


def presets_payload() -> list[dict]:
    """The catalog as the app receives it."""
    return [dict(p) for p in COMPONENT_PRESETS]


def preset_for(name_ar: str) -> Optional[dict]:
    name = (name_ar or "").strip()
    for preset in COMPONENT_PRESETS:
        if preset["name_ar"] == name:
            return dict(preset)
    return None
