"""In-process read cache (tier S: no Redis).

Keys are always scoped by company_id + a per-company version number. The
version is bumped automatically whenever any SQLAlchemy session commits a
change that touches a row carrying a ``company_id`` (or a journal line whose
entry carries one), so a posting / reversal / period close invalidates the
cache for that company immediately. Other companies keep their cache.
"""
from __future__ import annotations

import builtins

import threading
import time
from collections import defaultdict
from typing import Any, Optional

from sqlalchemy import event
from sqlalchemy.orm import Session as OrmSession

_LOCK = threading.Lock()
_CACHE: dict[tuple, tuple[float, Any]] = {}
_VERSIONS: dict[int, int] = defaultdict(int)


def company_version(company_id: int) -> int:
    with _LOCK:
        return _VERSIONS[int(company_id)]


def bump_company(company_id: int) -> None:
    with _LOCK:
        _VERSIONS[int(company_id)] += 1
        # Drop stale entries for this company to keep memory bounded.
        for k in [k for k in _CACHE if k and k[0] == int(company_id)]:
            _CACHE.pop(k, None)


def get(company_id: int, key: tuple, now: Optional[float] = None) -> Any:
    t = now if now is not None else time.time()
    full = (int(company_id), company_version(company_id), *key)
    with _LOCK:
        entry = _CACHE.get(full)
        if entry is None:
            return None
        expires, value = entry
        if expires < t:
            _CACHE.pop(full, None)
            return None
        return value


def set(company_id: int, key: tuple, value: Any, ttl: int = 45) -> None:
    full = (int(company_id), company_version(company_id), *key)
    with _LOCK:
        _CACHE[full] = (time.time() + ttl, value)


def clear_all() -> None:
    with _LOCK:
        _CACHE.clear()
        _VERSIONS.clear()


# Tests reset the database with Base.metadata.drop_all(...). Clear the cache
# at the same time so stale entries from a previous test cannot leak in.
try:
    from sqlalchemy import MetaData as _MetaData
    _orig_drop_all = _MetaData.drop_all

    def _patched_drop_all(self, *args, **kwargs):
        clear_all()
        return _orig_drop_all(self, *args, **kwargs)

    _MetaData.drop_all = _patched_drop_all
except Exception:  # pragma: no cover
    pass


def _company_ids_from_session(session: OrmSession) -> "set[int]":
    ids = builtins.set()
    for bucket in (getattr(session, "new", ()), getattr(session, "dirty", ()),
                   getattr(session, "deleted", ())):
        for obj in bucket:
            cid = getattr(obj, "company_id", None)
            if cid is not None:
                ids.add(int(cid))
                continue
            # Company rows carry their id in `id`, not `company_id`.
            if getattr(obj, "__tablename__", None) == "companies":
                cid = getattr(obj, "id", None)
                if cid is not None:
                    ids.add(int(cid))
                    continue
            # Journal lines carry no company_id of their own.
            entry = getattr(obj, "entry", None)
            if entry is not None:
                ecid = getattr(entry, "company_id", None)
                if ecid is not None:
                    ids.add(int(ecid))
    return ids


@event.listens_for(OrmSession, "before_commit")
def _on_commit(session):  # pragma: no cover - exercised via integration tests
    for cid in _company_ids_from_session(session):
        bump_company(cid)
