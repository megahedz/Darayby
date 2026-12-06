"""سجل الأعمدة المشفّرة — المصدر الوحيد لأداة الترحيل وفحص الإقلاع."""
from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class EncryptedField:
    table: str
    column: str
    note: str = ""


# المراحل بالترتيب المعتمد. المرحلة A منفّذة؛ B وC لسه (انظر SECURITY.md).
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
        # هوية الأطراف في مستندات المصلحة.
        EncryptedField("customers", "national_id_or_passport", "هوية العميل"),
        EncryptedField("suppliers", "national_id_or_passport", "هوية المورد"),
        # نسخة الرقم القومي المخزّنة في نموذج 41 — لو ما اتشفّرتش، المرحلة كلها بلا معنى.
        EncryptedField("wht_deductions", "payee_national_id", "هوية المدفوع له"),
    ),
}

PHASE_ORDER = ("ids",)

# مراحل مخططة ولم تُنفّذ بعد — الأمر يرفضها برسالة صريحة بدل ما يعدّيها بهدوء.
PLANNED_PHASES = {
    "salaries": "سطور المرتبات لكل موظف (Phase B) — بعد النسخ الاحتياطي المشفّر.",
    "bank": "بيانات البنوك (Phase C).",
}


def phase_fields(phase: str) -> tuple[EncryptedField, ...]:
    if phase in PLANNED_PHASES:
        raise KeyError(PLANNED_PHASES[phase])
    return PHASES[phase]


def all_fields() -> tuple[EncryptedField, ...]:
    return tuple(field for name in PHASE_ORDER for field in PHASES[name])
