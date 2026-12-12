"""قفل الفترات المحاسبية: السنة المالية المقفولة لا تقبل قيودًا جديدة.

`FinancialYear.is_closed` هو المصدر الوحيد للحقيقة. القيد الافتتاحي وأي قيد
جديد لازم يمرّ على `ensure_period_open`، وإلا كان القفل بلا معنى.
"""
from __future__ import annotations

from datetime import date

from sqlalchemy.orm import Session

from app.models.operations import FinancialYear


class PeriodLockedError(ValueError):
    """التاريخ داخل سنة مالية مقفولة."""


def ensure_period_open(db: Session, company_id: int, entry_date: date) -> None:
    locked = (
        db.query(FinancialYear)
        .filter(
            FinancialYear.company_id == company_id,
            FinancialYear.start_date <= entry_date,
            FinancialYear.end_date >= entry_date,
            FinancialYear.is_closed.is_(True),
        )
        .first()
    )
    if locked is not None:
        raise PeriodLockedError(
            f"الفترة المحاسبية «{locked.name}» مقفولة — لا يمكن الترحيل فيها."
        )


__all__ = ["PeriodLockedError", "ensure_period_open"]
