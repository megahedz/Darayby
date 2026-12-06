"""Patch 11: حذف بيانات شركة بالكامل في معاملة واحدة.

بيستخدمه «حذف حساب + بيانات» من لوحة الإدارة، ومهمة التنظيف الدورية بعد
30 يوم حذف مؤقت. الترتيب مهم: `sorted_tables` بترتّب الأب قبل الابن، فبنمشي
عليها بالعكس (الابن الأول) عشان قيود المفاتيح الأجنبية ما تكسرش الحذف.

الجداول اللي مفيهاش `company_id` (بنود القيود/بنود الفواتير) بتتحذف عبر
الجدول الأب اللي فيه `company_id` (subquery على مفاتيحها الأجنبية).
"""
from __future__ import annotations

from sqlalchemy import delete, or_, select
from sqlalchemy.orm import Session

from app.models.base import Base
from app.models.company import Company, CompanyUser


def purge_company(db: Session, company_id: int) -> int:
    """حذف كل صفوف الشركة (مش الـ commit) — بيرجّع عدد الصفوف المحذوفة."""
    deleted = 0
    for table in reversed(Base.metadata.sorted_tables):
        if table.name in ("companies",):
            continue
        if "company_id" in table.c:
            result = db.execute(
                delete(table).where(table.c.company_id == company_id)
            )
            deleted += result.rowcount or 0
            continue
        # جدول ابن مش company-scoped: امسح اللي بيشاور على صفوف الشركة.
        clauses = []
        for fk in table.foreign_keys:
            parent = fk.column.table
            if "company_id" in parent.c:
                clauses.append(
                    fk.parent.in_(
                        select(parent.c.id).where(parent.c.company_id == company_id)
                    )
                )
        if clauses:
            result = db.execute(delete(table).where(or_(*clauses)))
            deleted += result.rowcount or 0
    db.query(CompanyUser).filter(CompanyUser.company_id == company_id).delete(
        synchronize_session=False
    )
    db.query(Company).filter(Company.id == company_id).delete(
        synchronize_session=False
    )
    deleted += 1
    return deleted
