"""التحقق من العامل الثاني لـ2FA — كود TOTP أو كود استرداد (Patch 13).

المكان الواحد اللي بيقرر «الكود ده صح؟» لكل المسارات المحمية: جلسة الإدارة
وrequire_platform_admin. كود الاسترداد بيتستهلك هنا (used_at)، والفشل
بيتحسب في login_attempts بنفس حد الدخول (5 في 15 دقيقة) عشان التخمين
ما يبقاش ممكن.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.auth import recovery, totp
from app.models.company import LoginAttempt, TotpRecoveryCode, User

MAX_FAILURES = 5
WINDOW_MINUTES = 15


def _identifier(user_id: int) -> str:
    return f"2fa:{user_id}"


def blocked(db: Session, user_id: int) -> bool:
    return db.query(LoginAttempt).filter(
        LoginAttempt.identifier == _identifier(user_id),
        LoginAttempt.success.is_(False),
        LoginAttempt.expires_at > datetime.now(timezone.utc),
    ).count() >= MAX_FAILURES


def record_failure(db: Session, user_id: int) -> None:
    db.add(LoginAttempt(
        identifier=_identifier(user_id),
        ip_address="2fa",
        success=False,
        expires_at=datetime.now(timezone.utc) + timedelta(minutes=WINDOW_MINUTES),
    ))
    db.commit()


def clear_failures(db: Session, user_id: int) -> None:
    db.query(LoginAttempt).filter(
        LoginAttempt.identifier == _identifier(user_id)
    ).delete()
    db.commit()


def wipe_codes(db: Session, user_id: int) -> None:
    """إبطال كل الأكواد (إيقاف 2FA أو إعادة التوليد)."""
    db.query(TotpRecoveryCode).filter(
        TotpRecoveryCode.user_id == user_id
    ).delete()


def replace_codes(db: Session, user_id: int) -> list[str]:
    """مجموعة جديدة تبطل القديمة — الكود الخام يرجع مرة واحدة فقط."""
    wipe_codes(db, user_id)
    codes = recovery.generate_codes()
    for code in codes:
        db.add(TotpRecoveryCode(user_id=user_id, code_hash=recovery.hash_code(code)))
    return codes


def remaining(db: Session, user_id: int) -> int:
    return db.query(TotpRecoveryCode).filter(
        TotpRecoveryCode.user_id == user_id,
        TotpRecoveryCode.used_at.is_(None),
    ).count()


def verify(db: Session, user: User, code: str) -> str | None:
    """'totp' أو 'recovery' (ويُستهلك) أو None."""
    code = (code or "").strip()
    if totp.verify(user.totp_secret or "", code):
        return "totp"
    normalized = recovery.normalize(code)
    if len(normalized) != recovery.CODE_LENGTH:
        return None
    row = (db.query(TotpRecoveryCode)
           .filter(TotpRecoveryCode.user_id == user.id,
                   TotpRecoveryCode.code_hash == recovery.hash_code(normalized),
                   TotpRecoveryCode.used_at.is_(None))
           .one_or_none())
    if row is None:
        return None
    row.used_at = datetime.now(timezone.utc)
    db.commit()
    return "recovery"


def check(db: Session, user: User, code: str) -> str | None:
    """verify + حد المحاولات. None = كود غلط (والعداد اتزاد). 429 عند التجاوز."""
    if blocked(db, user.id):
        raise HTTPException(429, "محاولات كتير غلط، حاول بعد 15 دقيقة")
    kind = verify(db, user, code)
    if kind is None:
        record_failure(db, user.id)
        return None
    clear_failures(db, user.id)
    return kind
