"""Patch 11: التنظيف الدوري للحسابات المحذوفة مؤقتًا.

«حذف حساب» بيعمل حذف مؤقت (deleted_at + is_active=False). بعد 30 يوم
المهمة دي بتمسح الحساب نهائيًا — ومعاه بيانات الشركة اللي هو المالك الوحيد
ليها — في معاملة واحدة لكل مستخدم.

التشغيل:
  * تلقائيًا عند إقلاع السيرفر (بعد ترقية المخطط)؛
  * أو يدويًا: `python -m app.maintenance` (من مجلد backend).

ما بيمسحش أدمن منصة أبدًا.
"""
from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone

from app.accounting.company_purge import purge_company
from app.auth.dependencies import is_platform_admin
from app.models.base import SessionLocal
from app.models.company import (
    Company, CompanyUser, SupportMessage, User, RefreshToken,
)
from app.models.misc import AuditLog
from app.models.sync import IdempotencyKey

DELETION_RETENTION_DAYS = 30
IDEMPOTENCY_RETENTION_DAYS = 90


def sole_owner_companies(db, user_id: int) -> list[Company]:
    """الشركات اللي المستخدم ده المالك الوحيد فيها (يعني حذفه بيمسح بياناتها)."""
    companies: list[Company] = []
    memberships = (
        db.query(CompanyUser)
        .filter(CompanyUser.user_id == user_id, CompanyUser.role == "owner")
        .all()
    )
    for membership in memberships:
        owners = (
            db.query(CompanyUser)
            .filter(CompanyUser.company_id == membership.company_id,
                    CompanyUser.role == "owner")
            .count()
        )
        if owners != 1:
            continue
        company = db.get(Company, membership.company_id)
        if company is not None:
            companies.append(company)
    return companies


def purge_user(db, user: User) -> dict:
    """حذف نهائي لمستخدم + بيانات شركاته (اللي هو مالكها الوحيد) + جلساته."""
    companies = sole_owner_companies(db, user.id)
    counts: dict[str, int] = {"companies": len(companies), "rows": 0}
    for company in companies:
        counts["rows"] += purge_company(db, company.id)
    db.query(CompanyUser).filter(CompanyUser.user_id == user.id).delete(
        synchronize_session=False
    )
    db.query(SupportMessage).filter(SupportMessage.user_id == user.id).delete(
        synchronize_session=False
    )
    db.query(RefreshToken).filter(RefreshToken.user_id == user.id).delete(
        synchronize_session=False
    )
    # سجلات التدقيق بتتحفظ بلا هوية المستخدم (ما نمسحش أثر الأفعال).
    db.query(AuditLog).filter(AuditLog.user_id == user.id).update(
        {AuditLog.user_id: None}, synchronize_session=False
    )
    db.delete(user)
    counts["rows"] += 1
    return counts


def purge_expired_deleted_users(db, *, retention_days: int = DELETION_RETENTION_DAYS,
                                now: datetime | None = None) -> list[dict]:
    """حذف نهائي لكل حساب deleted_at أقدم من المدة (30 يوم افتراضيًا)."""
    now = now or datetime.now(timezone.utc)
    cutoff = now - timedelta(days=retention_days)
    candidates = (
        db.query(User)
        .filter(User.deleted_at.is_not(None), User.deleted_at <= cutoff)
        .all()
    )
    purged: list[dict] = []
    for user in candidates:
        if is_platform_admin(user):
            continue
        user_id = user.id
        counts = purge_user(db, user)
        db.commit()
        purged.append({"user_id": user_id, **counts})
    return purged


def purge_expired_idempotency_keys(
    db, *, retention_days: int = IDEMPOTENCY_RETENTION_DAYS,
    now: datetime | None = None,
) -> int:
    """Patch 12: drop Idempotency-Key rows older than the retention window.

    90 days is far longer than any offline client can stay queued: a retry
    after that is treated as a brand-new request, which is the documented
    boundary of the replay guarantee.
    """
    now = now or datetime.now(timezone.utc)
    cutoff = now - timedelta(days=retention_days)
    deleted = (
        db.query(IdempotencyKey)
        .filter(IdempotencyKey.created_at <= cutoff)
        .delete(synchronize_session=False)
    )
    db.commit()
    return deleted


def run() -> str:
    with SessionLocal() as db:
        purged = purge_expired_deleted_users(db)
        idempotency = purge_expired_idempotency_keys(db)
    return json.dumps(
        {"purged": len(purged), "details": purged,
         "idempotency_keys_purged": idempotency},
        ensure_ascii=False,
    )


if __name__ == "__main__":  # pragma: no cover - CLI
    print(run())
