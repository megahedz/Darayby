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
from app.auth.security import decode_access_token, token_issued_at

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/auth/login")


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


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


def require_platform_admin(
    request: Request,
    token: str = Depends(oauth2_scheme),
    current_user: User = Depends(get_current_user),
) -> User:
    """حماية كل مسارات /admin/*:
      * غير الأدمن ياخد 404 (مش 403) — ما نكشفش حتى وجود اللوحة؛
      * لازم تسجيل دخول حديث (≤10 دقائق) بدل إعادة كتابة كلمة المرور؛
      * لو الأدمن فعّل 2FA، الكود إلزامي في هيدر X-TOTP-Code.
    """
    if not is_platform_admin(current_user):
        raise HTTPException(status_code=404, detail="الصفحة غير موجودة.")
    # TOTP (2FA) is mandatory for /admin/* access
    if not current_user.totp_enabled:
        raise HTTPException(status_code=404, detail="الصفحة غير موجودة.")
    issued = token_issued_at(token)
    if issued is None or (
        datetime.now(timezone.utc) - issued
    ) > timedelta(minutes=ADMIN_FRESH_LOGIN_MINUTES):
        raise HTTPException(
            status_code=401,
            detail="لأمان حسابك: سجّل الدخول من جديد قبل فتح لوحة الإدارة "
                   "(الدخول صالح للوحة 10 دقائق).",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if current_user.totp_enabled:
        from app.auth import totp
        code = request.headers.get("x-totp-code", "")
        if not totp.verify(current_user.totp_secret or "", code):
            raise HTTPException(
                status_code=401,
                detail="كود المصادقة الثنائية (2FA) مطلوب أو غير صحيح.",
                headers={"WWW-Authenticate": "Bearer"},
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
