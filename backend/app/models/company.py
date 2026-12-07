from sqlalchemy import Column, Integer, String, Boolean, ForeignKey, Numeric, Date, DateTime
from datetime import datetime
from sqlalchemy.orm import relationship
from .base import Base, SyncableMixin, TimestampMixin


class User(Base, TimestampMixin):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True)
    full_name = Column(String(150), nullable=False)
    phone = Column(String(30), unique=True, nullable=False)
    email = Column(String(150), unique=True, nullable=True)
    password_hash = Column(String(255), nullable=False)
    is_active = Column(Boolean, default=True, nullable=False)
    email_verified = Column(Boolean, default=False, nullable=False)
    phone_verified = Column(Boolean, default=False, nullable=False)
    # Email verification code (6 digits), expiry (15 min), and attempt counter
    verification_code = Column(String(6), nullable=True)
    verification_code_expires = Column(DateTime, nullable=True)
    verification_attempts = Column(Integer, default=0, nullable=False)
    # When email was last verified / changed (for admin gate)
    email_verified_at = Column(DateTime(timezone=True), nullable=True)
    # Last time email was changed (for admin gate cooldown)
    email_changed_at = Column(DateTime(timezone=True), nullable=True)
    # آخر ظهور — للإحصائيات المجمّعة فقط (أونلاين/نشط/متوقف)، مش محتوى العمل.
    last_seen_at = Column(DateTime(timezone=True), nullable=True)
    # الموافقة على سياسة الخصوصية: وقت القبول + إصدار السياسة المقبول.
    privacy_accepted_at = Column(DateTime(timezone=True), nullable=True)
    privacy_policy_version = Column(String(20), nullable=True)
    # 2FA اختياري (TOTP) — يصبح إلزاميًا لأدمن المنصة بمجرد تفعيله.
    totp_secret = Column(String(64), nullable=True)
    totp_enabled = Column(Boolean, default=False, nullable=False)
    # Patch 10: أي توكن صادر قبل اللحظة دي يتلغي (تغيير كلمة المرور /
    # تسجيل الخروج من كل الأجهزة) — من غير ما نستنى انتهاء صلاحيته.
    password_changed_at = Column(DateTime(timezone=True), nullable=True)
    sessions_revoked_at = Column(DateTime(timezone=True), nullable=True)

class TotpRecoveryCode(Base, TimestampMixin):
    """Patch 13: كود استرداد لمرة واحدة لـ2FA (لو الموبايل ضاع).

    بنخزّن HMAC فقط — الكود الخام بيتعرض للأدمن مرة واحدة عند التفعيل أو
    إعادة التوليد، ومستحيل نرجّعه تاني من القاعدة. used_at = مستهلك.
    """
    __tablename__ = "totp_recovery_codes"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False, index=True)
    code_hash = Column(String(64), nullable=False, index=True)
    used_at = Column(DateTime(timezone=True), nullable=True)


class RefreshToken(Base, TimestampMixin):
    """Patch 11: refresh token مربوط بجهاز واحد — متخزّن hashed فقط.

    كل توكن جديد في نفس العائلة (family_id) بيستبدل اللي قبله (rotation).
    إعادة استخدام توكن قديم = سرقة محتملة، فبنلغي العائلة كلها.
    """
    __tablename__ = "refresh_tokens"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False, index=True)
    token_hash = Column(String(64), nullable=False, unique=True, index=True)
    family_id = Column(String(36), nullable=False, index=True)
    device_label = Column(String(80), nullable=True)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    last_used_at = Column(DateTime(timezone=True), nullable=True)
    revoked_at = Column(DateTime(timezone=True), nullable=True)


class SupportMessage(Base, TimestampMixin):
    __tablename__ = "support_messages"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False, index=True)
    company_id = Column(Integer, ForeignKey("companies.id"), nullable=False, index=True)
    topic = Column(String(50), nullable=False)  # inquiry, problem, suggestion, service_training, other
    message = Column(String, nullable=False)
    # قناة الرد اللي المستخدم اختارها (مش حالة الرسالة).
    reply_channel = Column(String(20), nullable=False, default="email")  # email | whatsapp
    reply_contact = Column(String, nullable=True)  # إيميل/موبايل المستخدم للرد
    status = Column(String(20), nullable=False, default="new")  # new, replied, closed
    # حالة تسليم الرسالة للمالك: pending → sent / failed / skipped.
    delivery_status = Column(String(20), nullable=False, default="pending")
    delivery_attempts = Column(Integer, default=0, nullable=False)
    delivery_error = Column(String(255), nullable=True)
    app_version = Column(String(50), nullable=True)
    platform = Column(String(50), nullable=True)


class LoginAttempt(Base, TimestampMixin):
    __tablename__ = "login_attempts"

    id = Column(Integer, primary_key=True)
    identifier = Column(String(150), nullable=False)  # phone or email (lowercased)
    ip_address = Column(String(45), nullable=False)  # IPv4 or IPv6
    success = Column(Boolean, nullable=False)
    # Expires after 15 minutes or after successful login
    expires_at = Column(DateTime(timezone=True), nullable=False)


class Company(Base, TimestampMixin, SyncableMixin):
    __tablename__ = "companies"

    id = Column(Integer, primary_key=True)
    name = Column(String(200), nullable=False)
    business_type = Column(String(100), nullable=True)  # ورشة / محل / مقاولات ...
    currency = Column(String(10), nullable=False, default="EGP")
    fiscal_year_start_month = Column(Integer, nullable=False, default=1)  # 1..12
    vat_registered = Column(Boolean, default=True, nullable=False)  # الشركات المسجلة تضمن عمل الضريبة normally; الغير مسجلة تخفي الضريبة entirely
    vat_enabled = Column(Boolean, default=False, nullable=False)
    vat_rate = Column(Numeric(5, 2), nullable=False, default=0)  # e.g. 14.00 for Egypt's standard VAT
    inventory_enabled = Column(Boolean, default=False, nullable=False)
    is_demo = Column(Boolean, default=False, nullable=False)  # spec §58: demo data fully separated
    # «وضع الأصناف»: تعريف الأصناف فقط (كتالوج) بدون جرد كميات — البيع/الشراء
    # لا يسحب/يستلم مخزونًا ولا يمنع البيع بأكتر من الرصيد. مناسب لمكتب/خدمات.
    catalog_mode = Column(Boolean, default=False, nullable=False)
    # «البطاقة الضريبية» — تظهر في إشعار الخصم وشهادة الخصم (قانون 91 لسنة 2005).
    tax_card_no = Column(String(50), nullable=True)
    # تفعيل ضريبة الخصم على المبيعات/المشتريات: 1% توريدات، 3% خدمات، 5% استشارات.
    withholding_enabled = Column(Boolean, default=False, nullable=False)
    # دورية تقديم ض.ق.م: monthly (افتراضي) أو quarterly. النموذج 41 والمرتبات
    # تفضل شهرية دايمًا — الفلاج ده بيأثر على إقرارات ض.ق.م فقط.
    vat_filing_frequency = Column(String(10), nullable=False, default="monthly")
    # تعديلات قانون الضريبة على الدخل 2025 (التسهيلات الضريبية) — المالك
    # هو اللي يختارها؛ التطبيق ما يستنتجش حكم قانوني من نفسه.
    income_tax_amendments_2025 = Column(Boolean, default=False, nullable=False)
    facilitation_form8_obtained = Column(Boolean, default=False, nullable=False)
    facilitation_form8_no = Column(String(50), nullable=True)
    facilitation_form8_date = Column(Date, nullable=True)
    # نظام الدفعات (خاضع للضريبة وقت التحصيل) — بيوقف الخصم والإضافة في
    # الاتجاهين، طبقًا لنص البند 5 في مواصفة المالك.
    advance_payments_regime = Column(Boolean, default=False, nullable=False)


class CompanyUser(Base, TimestampMixin):
    """Join table: which users belong to which company, and their role (multi-company, spec §7)."""
    __tablename__ = "company_users"

    id = Column(Integer, primary_key=True)
    company_id = Column(Integer, ForeignKey("companies.id"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False, index=True)
    role = Column(String(30), nullable=False, default="owner")  # owner / accountant / staff
