"""سجل الأعمدة المشفّرة — المصدر الوحيد لأداة الترحيل وفحص الإقلاع.

المرحلة A = الهويات، B = مبالغ سطور المرتبات، C = بيانات البنوك.
أي عمود جديد حساس بيتضاف هنا قبل كتابة أي بيانات فيه، وإلا مش هيتشفّر
ومش هيتوسّع لـTEXT ومش هيتفحص عند الإقلاع.
"""
from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class EncryptedField:
    table: str
    column: str
    note: str = ""


# المراحل بالترتيب المعتمد — الباقي بيتنفّذ بالترتيب عشان المفتاح يفضل واحد.
PHASES: dict[str, tuple[EncryptedField, ...]] = {
    "ids": (
        # الهويات والجوازات وأرقام التأمينات/التصاريح.
        EncryptedField("employees", "national_id", "الرقم القومي"),
        EncryptedField("employees", "passport_no", "رقم الجواز"),
        EncryptedField("employees", "new_passport_no", "رقم الجواز الجديد"),
        EncryptedField("employees", "insurance_no", "رقم التأمينات"),
        EncryptedField("employees", "work_permit_no", "رقم تصريح العمل"),
        # بيانات اتصال الموظف الشخصية (mobile/email/address غير موجودة في
        # الموديل؛ `phone` هو الحقل الفعلي).
        EncryptedField("employees", "phone", "موبايل الموظف"),
        # Patch 23: تعويض يدوي لحصة العامل في التأمينات — مبلغ حساس.
        EncryptedField("employees", "insurance_override_amount", "تأمينات يدوية للموظف"),
        # هوية الأطراف في مستندات المصلحة.
        EncryptedField("customers", "national_id_or_passport", "هوية العميل"),
        EncryptedField("suppliers", "national_id_or_passport", "هوية المورد"),
        # نسخة الرقم القومي المخزّنة في نموذج 41 — لو ما اتشفّرتش، المرحلة كلها بلا معنى.
        EncryptedField("wht_deductions", "payee_national_id", "هوية المدفوع له"),
    ),
    # المرحلة B: مبالغ المرتبات على مستوى السطر. إجماليات `payroll_runs`
    # نفسها **غير** مشفّرة بوعي: نفس الأرقام موجودة في القيود المحاسبية
    # (`journal_entries` / `journal_entry_lines`) وهي غير مشفّرة، وتشفير
    # الإجماليات فقط بيوهم بحماية مش موجودة ويكسر أي تجميع مستقبلي.
    "salaries": (
        EncryptedField("employee_salary_components", "amount", "مبلغ بند الراتب الثابت"),
        EncryptedField("payroll_lines", "gross", "الأجر الشامل"),
        EncryptedField("payroll_lines", "insurable_wage", "الأجر التأميني"),
        EncryptedField("payroll_lines", "employee_si", "تأمينات الموظف"),
        EncryptedField("payroll_lines", "employer_si", "تأمينات صاحب العمل"),
        EncryptedField("payroll_lines", "uhi_employee", "تأمين صحي — الموظف"),
        EncryptedField("payroll_lines", "uhi_employer", "تأمين صحي — صاحب العمل"),
        EncryptedField("payroll_lines", "taxable", "الوعاء الخاضع للضريبة"),
        EncryptedField("payroll_lines", "tax", "الضريبة المخصومة"),
        EncryptedField("payroll_lines", "martyrs_fund", "صندوق الشهداء"),
        EncryptedField("payroll_lines", "other_deductions", "خصومات أخرى"),
        EncryptedField("payroll_lines", "additions", "إضافات"),
        EncryptedField("payroll_lines", "net_pay", "الصافي"),
        EncryptedField("payroll_lines", "ytd_tax_before", "ضريبة السنة حتى الشهر"),
        # تفصيل الحساب خطوة بخطوة (JSON) فيه نفس الأرقام — تشفيره جزء من B.
        EncryptedField("payroll_lines", "breakdown", "تفصيل حساب السطر"),
        EncryptedField("payroll_line_items", "amount", "مبلغ بند السطر"),
    ),
    # المرحلة C: بيانات البنوك (أرقام حسابات وIBAN).
    "bank": (
        EncryptedField("employees", "bank_account", "حساب الموظف البنكي"),
        EncryptedField("suppliers", "bank_details", "بيانات بنك المورد"),
        EncryptedField("bank_accounts", "account_number", "رقم حساب الشركة"),
        EncryptedField("bank_accounts", "iban", "IBAN"),
    ),
}

PHASE_ORDER = ("ids", "salaries", "bank")

# مراحل مخططة ولم تُنفّذ بعد — الأمر يرفضها برسالة صريحة بدل ما يعدّيها بهدوء.
PLANNED_PHASES: dict[str, str] = {}


def phase_fields(phase: str) -> tuple[EncryptedField, ...]:
    if phase in PLANNED_PHASES:
        raise KeyError(PLANNED_PHASES[phase])
    return PHASES[phase]


def all_fields() -> tuple[EncryptedField, ...]:
    return tuple(field for name in PHASE_ORDER for field in PHASES[name])
