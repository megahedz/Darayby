"""Patch 12 (Phase A) — tables the offline-sync contract needs.

`company_change_counters` is the single monotonic sequence per company that
`SyncableMixin.change_seq` values are drawn from: the client sends the last
value it saw and receives only newer rows (including tombstones).

`idempotency_keys` stores one row per accepted `Idempotency-Key`. A retry with
the same key and the same request replays the stored response instead of
creating a second document; the same key with a different request is a 409.
Rows older than 90 days are purged by the maintenance job.
"""
from sqlalchemy import (
    BigInteger, Column, DateTime, ForeignKey, Integer, String, Text,
    UniqueConstraint,
)

from .base import Base, utcnow


class CompanyChangeCounter(Base):
    __tablename__ = "company_change_counters"

    company_id = Column(Integer, ForeignKey("companies.id"), primary_key=True)
    last_seq = Column(BigInteger, nullable=False, default=0)


class IdempotencyKey(Base):
    __tablename__ = "idempotency_keys"
    __table_args__ = (
        UniqueConstraint("company_id", "key", name="uq_idempotency_company_key"),
    )

    id = Column(Integer, primary_key=True)
    company_id = Column(Integer, ForeignKey("companies.id"), nullable=False, index=True)
    key = Column(String(64), nullable=False)
    endpoint = Column(String(200), nullable=False)
    request_hash = Column(String(64), nullable=False)
    # NULL response_body = the original request is still running (or it died
    # mid-flight; a retry after IN_FLIGHT_SECONDS takes the row over).
    response_status = Column(Integer, nullable=True)
    response_body = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), default=utcnow, nullable=False)
