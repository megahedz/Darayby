"""
TOTP (RFC 6238) بدون أي مكتبة إضافية — تطبيق 2FA اختياري لحساب لوحة الإدارة.

البند 4 من Patch 7: «2FA (TOTP) موصى به بشدة، ويصبح إلزاميًا لأدمن المنصة
بمجرد تفعيله». الأدمن هو اللي يفعّله من حسابه، وبعد التفعيل كل مسار /admin/*
يطلب الكود في هيدر X-TOTP-Code.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import os
import struct
import time
from urllib.parse import quote


def generate_secret() -> str:
    """مفتاح عشوائي 160-bit بصيغة Base32 (بدون padding) — متوافق مع Google
    Authenticator وAuthy وغيرهم."""
    return base64.b32encode(os.urandom(20)).decode("ascii").rstrip("=")


def _normalize(secret: str) -> bytes:
    secret = (secret or "").strip().replace(" ", "").upper()
    padding = "=" * (-len(secret) % 8)
    return base64.b32decode(secret + padding, casefold=True)


def code_at(secret: str, counter: int) -> str:
    digest = hmac.new(_normalize(secret), struct.pack(">Q", counter), hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    value = struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF
    return f"{value % 1_000_000:06d}"


def now_code(secret: str, at: float | None = None) -> str:
    return code_at(secret, int((at if at is not None else time.time()) // 30))


def verify(secret: str, code: str, window: int = 1) -> bool:
    """يقبل الكود الحالي ± خطوة زمنية (30 ثانية) لتفاوت ساعة الهاتف."""
    code = (code or "").strip()
    if not secret or len(code) != 6 or not code.isdigit():
        return False
    try:
        counter = int(time.time() // 30)
        return any(hmac.compare_digest(code_at(secret, counter + d), code)
                   for d in range(-window, window + 1))
    except Exception:
        return False


def provisioning_uri(secret: str, account_email: str, issuer: str = "Darayby") -> str:
    """otpauth:// URI اللي بيتحوّل QR في التطبيق — يفيد الأدمن يضيف الحساب
    في تطبيق المصادقة."""
    label = quote(f"{issuer}:{account_email}", safe="")
    return (
        f"otpauth://totp/{label}"
        f"?secret={secret}&issuer={quote(issuer)}&algorithm=SHA1&digits=6&period=30"
    )
