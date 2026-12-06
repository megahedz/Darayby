"""أنواع SQLAlchemy اللي بتشفّر العمود شفافًا.

الكود اللي بيقرأ/يكتب `employee.national_id` مش بيعرف إن القيمة مشفّرة:
الـTypeDecorator بيشفّر في `process_bind_param` ويفك في `process_result_value`.

قاعدة صارمة: **مفيش كتابة نص صريح لحقل حساس**. لو `APP_MASTER_KEY` ناقص،
الكتابة بترفع `CryptoKeyMissing` بدل ما تحفظ القيمة كما هي — الحماية ما
تتعطّلش بصمت أبدًا.
"""
from __future__ import annotations

from sqlalchemy import Text
from sqlalchemy.types import TypeDecorator

from app import crypto


class EncryptedString(TypeDecorator):
    """نص مشفّر: القيمة في القاعدة `enc:v1:<kid>:<payload>`، وفي بايثون نص عادي.

    impl = Text لأن ciphertext أطول من الأعمدة الأصلية (VARCHAR(20) مثلًا).
    """

    impl = Text
    cache_ok = True

    def __init__(self, table: str, column: str, **kwargs):
        self.table = table
        self.column = column
        super().__init__(**kwargs)

    def copy(self, **kw):  # type: ignore[override]
        return self.__class__(self.table, self.column, **kw)

    def process_bind_param(self, value, dialect):  # noqa: ANN001
        if value is None:
            return None
        text = str(value)
        if text == "":
            return ""
        if crypto.is_encrypted(text):
            # إعادة كتابة قيمة كانت مشفّرة أصلًا (مثل نسخ صف من SQL خام أو
            # استرجاع نسخة) — نتأكد إنها بنفس المفتاح بدل ما نشفّرها مرتين.
            if crypto.encrypted_key_id(text) != crypto.key_fingerprint():
                raise crypto.CryptoError(
                    "قيمة مشفّرة بمفتاح مختلف عن APP_MASTER_KEY الحالي — "
                    "لا يمكن كتابتها قبل الترحيل بالمفتاح الصحيح."
                )
            return text
        return crypto.encrypt_value(text, table=self.table, column=self.column)

    def process_result_value(self, value, dialect):  # noqa: ANN001
        return crypto.decrypt_value(value, table=self.table, column=self.column)
