"""تشفير الحقول الحساسة على مستوى العمود (AES-256-GCM).

الغرض: أرقام الهوية/الجوازات/بيانات الاتصال الشخصية ما تتخزنش نصًا صريحًا
في قاعدة البيانات. التشفير بيحصل في طبقة الـORM (`app/models/encrypted_types.py`)
وعلى مستوى الصف في أداة الترحيل، والقيمة المشفّرة بتبان للباقي نصًا عاديًا.

## المفتاح

مفتاح واحد في البيئة: `APP_MASTER_KEY` = 32 بايت بترميز base64/base64url.
منه تُشتقّق مفاتيح فرعية بـHKDF-SHA256 (info مختلف لكل غرض)، فمفيش مفتاح
تاني نحفظه للنسخ الاحتياطي أو للفهارس العمياء.

**لا يُطبع المفتاح ولا أي جزء منه في أي سجل.** اللي بيتطبع هو `key_id`:
أول 8 hex من SHA-256 للمفتاح الفرعي — معرّف عام يكشف المفتاح الغلط بدون
ما يفشي المفتاح.

## صيغة القيمة

    enc:v1:<key_id>:<base64url(nonce || ciphertext || tag)>

* nonce = 12 بايت عشوائي لكل قيمة (GCM مش آمن بإعادة nonce)؛
* AAD = `hesabatak:v1:<table>.<column>` — فقيمة مشفّرة لعمود ما تتقريش
  في عمود تاني ولا تتزرع بين الصفوف؛
* `key_id` بيخلّي المفتاح الغلط يتكتشف قبل أي كتابة، وبيسمح بدوران المفتاح
  لاحقًا (v2) مع إعادة تشفير بـ`python -m app.tools.encrypt_existing`.

## القيم القديمة

أي قيمة مش بادئة بـ`enc:v1:` بتُقرأ كما هي (نص قديم). ده مقصود: الترحيل
يدوي وبأمر منفصل، والسيرفر لازم يشتغل قبل الترحيل وبعده. الكتابة الجديدة
دايمًا مشفّرة.
"""
from __future__ import annotations

import base64
import hashlib
import os
import re
import secrets
from functools import lru_cache

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

ENV_VAR = "APP_MASTER_KEY"
PREFIX = "enc:v1"
NONCE_BYTES = 12
KEY_BYTES = 32

FIELD_INFO = b"hesabatak/field/v1"
BACKUP_INFO = b"hesabatak/backup/v1"
BLIND_INDEX_INFO = b"hesabatak/blind-index/v1"


class CryptoError(Exception):
    """خطأ تشفير برسالة عربية آمنة للعرض/السجل."""


class CryptoKeyMissing(CryptoError):
    pass


class CryptoKeyInvalid(CryptoError):
    pass


class DecryptError(CryptoError):
    pass


# ------------------------------------------------------------------ المفتاح
def parse_master_key(raw: str | None) -> bytes:
    """يفكّ `APP_MASTER_KEY` إلى 32 بايت، أو يرفع خطأً واضحًا.

    بيقبل base64url أو base64 القياسي، بحشوة أو بدونها (النسخ من مدير
    كلمات المرور بيسقط الحشوة أحيانًا).
    """
    value = (raw or "").strip()
    if not value:
        raise CryptoKeyMissing(
            f"{ENV_VAR} غير مضبوط. ولّد مفتاحًا واحفظه قبل تشغيل أي شيء "
            "بيلمس الحقول المشفّرة (انظر SECURITY.md)."
        )
    if any(ch.isspace() for ch in value):
        raise CryptoKeyInvalid(f"{ENV_VAR} فيه مسافات — انسخ القيمة كاملة بدون أسطر جديدة.")
    normalized = value.replace("-", "+").replace("_", "/")
    normalized += "=" * (-len(normalized) % 4)
    try:
        key = base64.b64decode(normalized, validate=True)
    except Exception as exc:  # noqa: BLE001
        raise CryptoKeyInvalid(f"{ENV_VAR} ليس base64 صالحًا.") from exc
    if len(key) != KEY_BYTES:
        raise CryptoKeyInvalid(
            f"{ENV_VAR} لازم يكون {KEY_BYTES} بايت (44 حرفًا base64 تقريبًا) "
            f"— المقروء {len(key)} بايت."
        )
    return key


def generate_master_key() -> str:
    """مفتاح جديد جاهز للصق في البيئة (base64url بدون حشوة)."""
    return base64.urlsafe_b64encode(secrets.token_bytes(KEY_BYTES)).decode().rstrip("=")


@lru_cache(maxsize=8)
def _derive(raw: str, info: bytes) -> bytes:
    master = parse_master_key(raw)
    return HKDF(
        algorithm=hashes.SHA256(), length=KEY_BYTES, salt=None, info=info
    ).derive(master)


def _raw_key() -> str:
    raw = (os.environ.get(ENV_VAR) or "").strip()
    if not raw:
        raise CryptoKeyMissing(
            f"{ENV_VAR} غير مضبوط — لا يمكن تشفير/فك تشفير الحقول الحساسة."
        )
    return raw


def field_key() -> bytes:
    return _derive(_raw_key(), FIELD_INFO)


def backup_key() -> bytes:
    return _derive(_raw_key(), BACKUP_INFO)


def blind_index_key() -> bytes:
    return _derive(_raw_key(), BLIND_INDEX_INFO)


def key_id_for(key: bytes) -> str:
    return hashlib.sha256(key).hexdigest()[:8]


def key_fingerprint() -> str:
    """معرّف المفتاح الحالي — آمن للطباعة في السجلات والتقارير."""
    return key_id_for(field_key())


def verify_master_key() -> str:
    """يتأكد إن المفتاح موجود وصالح، ويرجّع الـkey_id (بدون طباعة المفتاح)."""
    return key_fingerprint()


# ------------------------------------------------------------- تشفير/فك
def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def _unb64(text: str) -> bytes:
    padded = text + "=" * (-len(text) % 4)
    return base64.urlsafe_b64decode(padded)


def aad_for(table: str, column: str) -> bytes:
    return f"hesabatak:v1:{table}.{column}".encode()


def is_encrypted(value: object) -> bool:
    return isinstance(value, str) and value.startswith(PREFIX + ":")


def encrypted_key_id(value: str) -> str | None:
    """الـkey_id من قيمة مشفّرة (None لو القيمة نص قديم)."""
    if not is_encrypted(value):
        return None
    parts = value.split(":", 3)
    return parts[2] if len(parts) == 4 else None


def encrypt_value(value: str, *, table: str, column: str) -> str:
    """يشفّر نصًا. النص الفاضي يفضل فاضي (مفيش معلومة تُخفي)."""
    if value is None:
        return None  # type: ignore[return-value]
    text = str(value)
    if text == "":
        return ""
    key = field_key()
    nonce = secrets.token_bytes(NONCE_BYTES)
    sealed = AESGCM(key).encrypt(nonce, text.encode("utf-8"), aad_for(table, column))
    return f"{PREFIX}:{key_id_for(key)}:{_b64(nonce + sealed)}"


def decrypt_value(value: object, *, table: str, column: str) -> str | None:
    """يفك قيمة مشفّرة، ويمرّر النص القديم كما هو.

    قيمة مشفّرة بمفتاح مختلف ترفع `DecryptError` — أفضل من إرجاعها كما هي
    (نداء `len(...)` كان هيعدّي على ciphertext بنجاح ويفسد الحسابات).
    """
    if value is None:
        return None
    text = str(value)
    if not is_encrypted(text):
        return text
    parts = text.split(":", 3)
    if len(parts) != 4 or parts[1] != "v1":
        raise DecryptError("قيمة مشفّرة بصيغة غير معروفة.")
    kid, payload = parts[2], parts[3]
    key = field_key()
    if kid != key_id_for(key):
        raise DecryptError(
            "القيمة مشفّرة بمفتاح مختلف عن APP_MASTER_KEY الحالي."
        )
    try:
        blob = _unb64(payload)
        nonce, sealed = blob[:NONCE_BYTES], blob[NONCE_BYTES:]
        return AESGCM(key).decrypt(nonce, sealed, aad_for(table, column)).decode("utf-8")
    except Exception as exc:  # noqa: BLE001
        raise DecryptError("تعذّر فك تشفير القيمة (بيانات أو مفتاح غير صحيح).") from exc


# ------------------------------------------------------- فهرس البحث العمياء
def blind_index(value: object) -> str | None:
    """HMAC-SHA256 للبحث/منع التكرار بدون تخزين النص.

    مش مستخدم في المرحلة A (مفيش بحث SQL على الأعمدة المشفّرة)، لكنه جاهز
    لو احتجناه لاحقًا (مثال: منع تكرار الموظف بالرقم القومي).
    """
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    import hmac

    digest = hmac.new(blind_index_key(), text.encode("utf-8"), hashlib.sha256).hexdigest()
    return digest


_CIPHER_RE = re.compile(r"^enc:v1:[0-9a-f]{8}:")
