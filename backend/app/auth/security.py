"""
Password hashing (bcrypt) and JWT issuing/verification (spec §44).

SECRET_KEY: in real deployment this MUST come from an environment variable
(spec §78: never hardcode secrets). The fallback here is only so the app
runs out-of-the-box in local dev; app/main.py refuses to start with the
fallback key unless HESABATAK_ALLOW_DEV_SECRET=1 is set (see main.py).
"""
import hashlib
import os
import secrets
from datetime import datetime, timedelta, timezone
from typing import Optional

import jwt
from jwt import InvalidTokenError as JWTError
from passlib.context import CryptContext

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")

SECRET_KEY = os.environ.get("HESABATAK_SECRET_KEY", "dev-only-insecure-key-change-me")
ALGORITHM = "HS256"
# Patch 11: access token قصير (30 دقيقة) — أي تسريب منه عمره قصير. البقاء
# مسجّلًا بيتم بـ refresh token (30 يوم) بيتجدّد ويتبدّل مع كل استخدام.
ACCESS_TOKEN_EXPIRE_MINUTES = 30
REFRESH_TOKEN_DAYS = 30

# Patch 10: توكن جلسة إدارة قصير العمر (15 دقيقة) بعد كود 2FA صحيح،
# عشان التطبيق ما يطلبش كود في كل طلب /admin/*.
ADMIN_SESSION_MINUTES = 15


def new_refresh_token() -> str:
    """توكن عشوائي قوي (يُعرض على العميل مرة واحدة فقط)."""
    return secrets.token_urlsafe(48)


def hash_refresh_token(raw: str) -> str:
    """SHA-256 — التوكن نفسه ما بيتخزّنش في القاعدة أبدًا، فلو القاعدة
    اتسربت مش ممكن تُستخدم الجلسات."""
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def hash_password(plain_password: str) -> str:
    return pwd_context.hash(plain_password)


def verify_password(plain_password: str, password_hash: str) -> bool:
    return pwd_context.verify(plain_password, password_hash)


def create_access_token(*, user_id: int) -> str:
    now = datetime.now(timezone.utc)
    expire = now + timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    # iat = وقت إصدار التوكن: لوحة الإدارة بتطلب تسجيل دخول حديث (≤10 دقائق)
    # بدل إعادة كتابة كلمة المرور في كل مرة — البند 4 من Patch 7.
    # jti = معرّف فريد للتوكن: توكن جلسة الإدارة بيتربط بالتوكن ده بالذات.
    payload = {"sub": str(user_id), "exp": expire, "iat": now,
               "jti": secrets.token_urlsafe(12)}
    return jwt.encode(payload, SECRET_KEY, algorithm=ALGORITHM)


def token_issued_at(token: str) -> Optional[datetime]:
    """وقت إصدار التوكن (UTC) أو None لو التوكن غير صالح."""
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        issued = payload.get("iat")
        if issued is None:
            return None
        return datetime.fromtimestamp(int(issued), timezone.utc)
    except (JWTError, KeyError, ValueError, TypeError, OSError):
        return None


def token_claims(token: str) -> Optional[dict]:
    """كل claims التوكن بعد التحقق من التوقيع، أو None لو غير صالح/منتهي."""
    try:
        return jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except (JWTError, ValueError, TypeError, OSError):
        return None


def token_jti(token: str) -> Optional[str]:
    claims = token_claims(token)
    if not claims:
        return None
    jti = claims.get("jti")
    return str(jti) if jti else None


def create_admin_session_token(*, user_id: int, access_token: str) -> str:
    """جلسة إدارة 15 دقيقة مربوطة بالتوكن الحالي (sub + jti)."""
    now = datetime.now(timezone.utc)
    payload = {
        "sub": str(user_id),
        "typ": "admin_session",
        "ajti": token_jti(access_token) or "",
        "exp": now + timedelta(minutes=ADMIN_SESSION_MINUTES),
        "iat": now,
    }
    return jwt.encode(payload, SECRET_KEY, algorithm=ALGORITHM)


def verify_admin_session_token(token: str, *, user_id: int, access_token: str) -> bool:
    """صالح فقط لو للتوكن ده بالذات ولسه في مدة الـ15 دقيقة."""
    claims = token_claims(token)
    if not claims or claims.get("typ") != "admin_session":
        return False
    try:
        if int(claims.get("sub", "-1")) != int(user_id):
            return False
    except (TypeError, ValueError):
        return False
    bound = claims.get("ajti") or ""
    current = token_jti(access_token)
    if current:
        return bool(bound) and secrets.compare_digest(bound, current)
    return not bound


def decode_access_token(token: str) -> Optional[int]:
    """Returns the user_id encoded in the token, or None if invalid/expired."""
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        return int(payload["sub"])
    except (JWTError, KeyError, ValueError):
        return None
