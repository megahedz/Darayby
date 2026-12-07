from sqlalchemy import Column, Integer, String, Text, ForeignKey
from .base import Base, SyncableMixin, TimestampMixin, CompanyScopedMixin


class AuditLog(Base, TimestampMixin, CompanyScopedMixin):
    """Every sensitive action, per spec §45: who did what, to what, and what changed."""
    __tablename__ = "audit_logs"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True)
    action = Column(String(50), nullable=False)     # 'create_sale', 'void_invoice', ...
    entity_type = Column(String(50), nullable=False)
    entity_id = Column(Integer, nullable=True)
    old_value = Column(Text, nullable=True)          # JSON snapshot before
    new_value = Column(Text, nullable=True)          # JSON snapshot after


class PlatformAuditLog(Base, TimestampMixin):
    """سجل تدقيق لوحة الإدارة (البند 4 من Patch 7).

    نفس غرض audit_logs لكن من غير company_id: أفعال الأدمن على مستوى
    المنصة (عرض/إيقاف حساب، رد على رسالة…) مش مرتبطة بشركة معيّنة.
    كل عرض وكل فعل في /admin/* يكتب صف هنا: مين، إمتى، أي endpoint،
    وعلى أي مستخدم/رسالة.
    """
    __tablename__ = "platform_audit_logs"

    id = Column(Integer, primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True)   # الأدمن
    action = Column(String(50), nullable=False)      # view_users, deactivate_user, ...
    endpoint = Column(String(200), nullable=True)
    entity_type = Column(String(50), nullable=True)  # user | support_message
    entity_id = Column(Integer, nullable=True)
    detail = Column(Text, nullable=True)


class AppSetting(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    __tablename__ = "app_settings"
    id = Column(Integer, primary_key=True)
    key = Column(String(100), nullable=False)
    value = Column(Text, nullable=True)
