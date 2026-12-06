"""
FastAPI dependencies that:
  1. Identify the calling user from the Bearer token (get_current_user).
  2. Enforce that they actually belong to the company_id in the URL
     (verify_company_access) — this is spec §6/§44's "prevent a user from
     reaching another company's data" requirement, enforced on every
     request rather than trusted from the client.
"""
import os
from datetime import datetime, timedelta, timezone

from fastapi import Depends, HTTPException, Request, status
from fastapi.security import OAuth2PasswordBearer
from sqlalchemy.orm import Session

from app.models.base import SessionLocal
from app.models.company import User, CompanyUser
from app.auth.security import (
    ADMIN_SESSION_MINUTES,
    decode_access_token,
    token_issued_at,
    verify_admin_session_token,
)

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/auth/login")


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def _second(value: datetime) -> datetime:
    """بدقة الثانية: التوكن الجديد الصادر في نفس ثانية تغيير كلمة المرور
    لازم يفضل صالح، وjwt iat مقطوع للثانية أصلًا."""
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.replace(microsecond=0)


def _issued_before(issued, revoked_at) -> bool:
    """هل التوكن صدر قبل لحظة الإلغاء؟ (None = مفيش إلغاء)."""
    if revoked_at is None:
        return False
    if issued is None:
        return True
    return _second(issued) < _second(revoked_at)


def get_current_user(request: Request, token: str = Depends(oauth2_scheme), db: Session = Depends(get_db)) -> User:
    credentials_error = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="بيانات الدخول غير صحيحة أو انتهت صلاحيتها. سجّل الدخول مرة أخرى.",
        headers={"WWW-Authenticate": "Bearer"},
    )
    user_id = decode_access_token(token)
    if user_id is None:
        raise credentials_error
    user = db.query(User).filter(User.id == user_id, User.is_active.is_(True)).one_or_none()
    if user is None:
        raise credentials_error
    # Patch 10: كلمة المرور اتغيرت أو «تسجيل الخروج من كل الأجهزة» — أي توكن
    # أقدم من اللحظة دي مرفوض فورًا، من غير انتظار انتهاء صلاحيته (7 أيام).
    issued = token_issued_at(token)
    if _issued_before(issued, user.password_changed_at) or _issued_before(
        issued, user.sessions_revoked_at
    ):
        raise credentials_error
    # آخر ظهور — للإحصائيات المجمّعة فقط (أونلاين/نشط/متوقف). بنكتب مرة كل
    # 5 دقائق كحد أقصى عشان ما نحمّلش قاعدة البيانات بكتابة في كل طلب.
    try:
        now = datetime.now(timezone.utc)
        seen = user.last_seen_at
        if seen is not None and seen.tzinfo is None:
            seen = seen.replace(tzinfo=timezone.utc)
        if seen is None or now - seen > timedelta(minutes=5):
            user.last_seen_at = now
            db.commit()
    except Exception:  # noqa: BLE001 — فشل التتبّع ما يمنعش الطلب أبدًا
        db.rollback()
    return user


# ------------------------------------------------------- platform admin (Patch 7)
def is_platform_admin(user: User) -> bool:
    """أدمن المنصة = إيميل موثّق موجود في PLATFORM_ADMIN_EMAILS.

    ما بنعرّفش الأدمن بالاسم أو اسم المستخدم: أي حد يقدر يسجّل باسم
    "Megahed" — الإيميل الموثّق فقط هو اللي يفتح اللوحة.
    """
    if user is None or not user.email_verified or not user.email:
        return False
    # If email was changed after verification, revoke admin privilege
    if user.email_changed_at and user.email_verified_at:
        from datetime import datetime, timezone
        if user.email_changed_at.replace(tzinfo=None) > user.email_verified_at.replace(tzinfo=None):
            return False
    admin_emails = os.environ.get("PLATFORM_ADMIN_EMAILS", "").strip()
    if not admin_emails:
        return False
    allowed = {e.strip().lower() for e in admin_emails.split(",") if e.strip()}
    return user.email.lower() in allowed


ADMIN_FRESH_LOGIN_MINUTES = 10

# Patch 10: مفتاح بيئي مؤقت (افتراضي 1). ADMIN_REQUIRE_2FA=0 بيوقف شرط
# «لازم 2FA» والكود فقط — كل باقي الحمايات شغالة — عشان المالك ما يتقفلش
# برة اللوحة قبل ما واجهة الـ2FA تتشحن. هيتشال في الباتش الجاي.
_ADMIN_2FA_WARNING_LOGGED = False


def admin_2fa_required() -> bool:
    raw = os.environ.get("ADMIN_REQUIRE_2FA", "1").strip().lower()
    return raw not in {"0", "false", "no", "off"}


def _admin_denied(status_code: int, code: str, message: str) -> HTTPException:
    """رد منظّم: code ثابت للعميل + رسالة عربية للعرض.

    FastAPI بيرجّعه كـ {"detail": {"code": ..., "message": ...}} — التطبيق
    بيقرأ الكود ويقرر يعرض شيت الكود ولا شاشة إعداد 2FA ولا يعيد الدخول.
    """
    return HTTPException(
        status_code=status_code,
        detail={"code": code, "message": message},
        headers={"WWW-Authenticate": "Bearer"},
    )


admin_denied = _admin_denied  # اسم عام لاستخدام المسارات (POST /admin/session)


def require_platform_admin(
    request: Request,
    token: str = Depends(oauth2_scheme),
    current_user: User = Depends(get_current_user),
) -> User:
    """حماية كل مسارات /admin/*:
      * غير الأدمن ياخد 404 (مش 403) — ما نكشفش حتى وجود اللوحة؛
      * أدمن منصة لسه مفعّلش 2FA → 403 admin_2fa_setup_required؛
      * تسجيل دخول أقدم من 10 دقائق → 401 admin_fresh_login_required؛
      * كود TOTP غلط/ناقص → 401 admin_2fa_code_required؛
      * أو توكن جلسة إدارة (15 دقيقة) صادر من POST /admin/session.
    """
    global _ADMIN_2FA_WARNING_LOGGED
    if not is_platform_admin(current_user):
        raise HTTPException(status_code=404, detail="الصفحة غير موجودة.")
    if not admin_2fa_required():
        if not _ADMIN_2FA_WARNING_LOGGED:
            _ADMIN_2FA_WARNING_LOGGED = True
            print(
                "[startup] WARNING: ADMIN_REQUIRE_2FA=0 — لوحة الإدارة مفتوحة "
                "لأدمن المنصة بدون كود 2FA. مؤقت فقط.",
                flush=True,
            )
        return current_user
    if not current_user.totp_enabled:
        raise _admin_denied(
            403, "admin_2fa_setup_required",
            "فعّل المصادقة الثنائية الأول من «حسابي ← الأمان ← المصادقة الثنائية»، "
            "وبعدها افتح لوحة الإدارة.",
        )
    # جلسة إدارة صالحة (15 دقيقة) تغني عن الكود في كل طلب — وتغني كمان عن
    # شرط «الدخول حديث»، لأن الجلسة نفسها أقصر عمرًا ومربوطة بالتوكن الحالي.
    session_token = request.headers.get("x-admin-session", "")
    if session_token and verify_admin_session_token(
        session_token, user_id=current_user.id, access_token=token
    ):
        return current_user
    issued = token_issued_at(token)
    if issued is None or (
        datetime.now(timezone.utc) - issued
    ) > timedelta(minutes=ADMIN_FRESH_LOGIN_MINUTES):
        raise _admin_denied(
            401, "admin_fresh_login_required",
            "لأمان حسابك: سجّل الدخول من جديد قبل فتح لوحة الإدارة "
            "(الدخول صالح للوحة 10 دقائق).",
        )
    from app.auth import totp
    code = request.headers.get("x-totp-code", "")
    if not totp.verify(current_user.totp_secret or "", code):
        raise _admin_denied(
            401, "admin_2fa_code_required",
            "كود المصادقة الثنائية (2FA) مطلوب أو غير صحيح.",
        )
    return current_user


def verify_company_access(
    company_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> CompanyUser:
    """
    Every /companies/{company_id}/... route depends on this. It's what
    actually stops user A from reading/writing company B's data just by
    changing the number in the URL — company_id alone was never enough.
    """
    membership = (
        db.query(CompanyUser)
        .filter(CompanyUser.company_id == company_id, CompanyUser.user_id == current_user.id)
        .one_or_none()
    )
    if membership is None:
        # Deliberately the same 404 whether the company doesn't exist or the
        # user just isn't a member of it — don't leak which companies exist.
        raise HTTPException(status_code=404, detail="الشركة غير موجودة.")
    return membership


# ----------------------------------------------------------------- roles (Phase 7)
# What each role may do, in plain Arabic the UI can also display.
# "data_entry" (مسجل بيانات): يسجّل العمليات فقط — لا يرى التقارير المالية
# ولا يصدّر ولا ينسخ احتياطيًا؛ أنشأه صاحب الشركة ليكتب يومية البيع/الشراء فقط.
ROLE_PERMISSIONS = {
    "owner": {
        "view", "record", "manage_team", "manage_settings", "export", "backup",
    },
    "accountant": {"view", "record", "export", "backup"},
    "data_entry": {"record"},
    "staff": {"view"},
}


class RoleChecker:
    """FastAPI dependency factory: RoleChecker("manage_team") rejects the
    call with 403 unless the caller's company role carries that permission.
    Reading (GET) stays open to every member; this only guards mutations."""

    def __init__(self, permission: str):
        self.permission = permission

    def __call__(self, membership: CompanyUser = Depends(verify_company_access)) -> CompanyUser:
        if self.permission not in ROLE_PERMISSIONS.get(membership.role, set()):
            raise HTTPException(
                status_code=403,
                detail="صلاحيتك لا تسمح بهذه العملية. تواصل مع مدير النظام.",
            )
        return membership
