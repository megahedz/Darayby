"""أكواد استرداد 2FA — Patch 13.

10 أكواد لمرة واحدة، كل واحد 8 أحرف بصيغة ``ABCD-EFGH`` من أبجدية بدون
الحروف/الأرقام المتشابهة (I/O/0/1) عشان تُقرأ من ورقة بسهولة. القاعدة
بتخزّن HMAC-SHA256 فقط (بمفتاح الخادم)، فلو القاعدة اتسربت مفيش كود صالح.
"""
from __future__ import annotations

import hashlib
import hmac
import secrets

from app.auth.security import SECRET_KEY

CODE_COUNT = 10
CODE_LENGTH = 8
_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # بدون I, O, 0, 1


def generate_code() -> str:
    raw = "".join(secrets.choice(_ALPHABET) for _ in range(CODE_LENGTH))
    return f"{raw[:4]}-{raw[4:]}"


def generate_codes(count: int = CODE_COUNT) -> list[str]:
    return [generate_code() for _ in range(count)]


def normalize(code: str) -> str:
    """يقبل ABCD-EFGH أو abcdefgh أو بمسافات — يرجع 8 أحرف كبيرة."""
    return (code or "").strip().upper().replace("-", "").replace(" ", "")


def hash_code(code: str) -> str:
    return hmac.new(
        SECRET_KEY.encode("utf-8"), normalize(code).encode("utf-8"), hashlib.sha256
    ).hexdigest()
