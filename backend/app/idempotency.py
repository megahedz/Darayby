"""Patch 12 (Phase A) — `Idempotency-Key` for the document-creating writes.

Applied as HTTP middleware (not per-endpoint) so every existing write endpoint
gets exactly the same contract without touching its body: the key is scoped to
the company in the path, the request fingerprint covers method + path + query +
body (these endpoints take their values as query parameters), and the stored
response — status and JSON body — is replayed verbatim on a retry.

Failure handling
----------------
* the same key with a different request → 409 `idempotency_conflict`;
* a retry while the original is still running → 409
  `idempotency_in_progress` + `Retry-After`, unless the reservation is older
  than IN_FLIGHT_SECONDS (a crashed request), in which case the retry takes the
  row over;
* 5xx, 401 and redirects delete the reservation so a real retry is possible —
  an internal error or an expired session must never freeze a document under
  its key;
* 4xx are stored: retrying a validation/locked-period rejection must keep
  returning the same Arabic reason instead of silently creating something
  different.

The replay path re-checks company membership itself: the stored body contains
company data, and a key is client-chosen, so without that check a member of
another company could read it by guessing the key.
"""
from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime, timedelta, timezone

from fastapi import Request
from fastapi.responses import JSONResponse, Response
from starlette.concurrency import run_in_threadpool

from app.auth.security import decode_access_token
from app.models.base import SessionLocal, utcnow
from app.models.company import CompanyUser
from app.models.sync import IdempotencyKey

IN_FLIGHT_SECONDS = 120
MAX_KEY_LENGTH = 64

# Exactly the writes that create accounting documents or master data. The
# review/approval/export endpoints are online-only (Phase C) and stay out.
IDEMPOTENT_PATH = re.compile(
    r"^/companies/(?P<company_id>\d+)/"
    r"(?:operations/(?:sale|purchase|customer-payment|supplier-payment|expense|transfer)"
    r"|customers|suppliers|products|assets|opening-balances)$"
)

_KEY_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{7,63}$")


def _reject(status: int, detail: str, code: str, *, headers: dict | None = None) -> JSONResponse:
    from app.errors import code_label

    return JSONResponse(
        status_code=status,
        content={"detail": detail, "code": code, "code_label": code_label(code)},
        headers=headers,
    )


def _bearer(request: Request) -> str:
    header = request.headers.get("authorization", "")
    scheme, _, token = header.partition(" ")
    return token.strip() if scheme.lower() == "bearer" else ""


def _fingerprint(request: Request, body: bytes) -> str:
    payload = "\n".join((
        request.method,
        request.url.path,
        request.url.query,
        hashlib.sha256(body).hexdigest(),
    ))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def _aware(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value


async def _collect_body(response) -> bytes | None:
    chunks: list[bytes] = []
    try:
        async for chunk in response.body_iterator:
            chunks.append(chunk if isinstance(chunk, bytes) else str(chunk).encode())
    except Exception:  # noqa: BLE001 — downloading/streaming responses are not cached
        return None
    return b"".join(chunks)


def install_idempotency(app) -> None:
    @app.middleware("http")
    async def idempotency_middleware(request: Request, call_next):
        match = IDEMPOTENT_PATH.match(request.url.path)
        if request.method != "POST" or match is None:
            return await call_next(request)
        key = (request.headers.get("idempotency-key") or "").strip()
        if not key:
            return await call_next(request)
        if not _KEY_RE.match(key):
            return _reject(
                400,
                f"مفتاح التكرار (Idempotency-Key) لازم يكون بين 8 و{MAX_KEY_LENGTH} حرفًا.",
                "validation_error",
            )
        company_id = int(match.group("company_id"))
        user_id = decode_access_token(_bearer(request))
        if user_id is None:
            # Let the endpoint answer 401 with its usual Arabic message.
            return await call_next(request)

        body = await request.body()

        def _reserve() -> tuple[str, IdempotencyKey | None]:
            """Return (action, row). action = replay | conflict | in_progress | proceed."""
            with SessionLocal() as db:
                member = (
                    db.query(CompanyUser)
                    .filter(CompanyUser.company_id == company_id,
                            CompanyUser.user_id == user_id)
                    .one_or_none()
                )
                if member is None:
                    return "unauthorised", None
                fingerprint = _fingerprint(request, body)
                row = (
                    db.query(IdempotencyKey)
                    .filter(IdempotencyKey.company_id == company_id,
                            IdempotencyKey.key == key)
                    .one_or_none()
                )
                if row is not None:
                    if row.request_hash != fingerprint:
                        return "conflict", None
                    if row.response_body is not None:
                        return "replay", row
                    age = utcnow() - _aware(row.created_at)
                    if age < timedelta(seconds=IN_FLIGHT_SECONDS):
                        return "in_progress", None
                    # A request that died mid-flight: take the reservation over.
                    row.response_status = None
                    db.commit()
                    return "proceed", None
                db.add(IdempotencyKey(
                    company_id=company_id,
                    key=key,
                    endpoint=request.url.path,
                    request_hash=fingerprint,
                ))
                db.commit()
                return "proceed", None

        action, row = await run_in_threadpool(_reserve)
        if action == "unauthorised":
            return await call_next(request)
        if action == "conflict":
            return _reject(
                409,
                "نفس مفتاح التكرار استُخدم قبل كده لطلب مختلف. استخدم مفتاحًا جديدًا.",
                "idempotency_conflict",
            )
        if action == "in_progress":
            return _reject(
                409,
                "الطلب ده قيد التنفيذ — استنى لحظة وجرّب تاني.",
                "idempotency_in_progress",
                headers={"Retry-After": "2"},
            )
        if action == "replay":
            try:
                content = json.loads(row.response_body)
            except ValueError:
                content = {"detail": row.response_body}
            return JSONResponse(
                status_code=row.response_status or 200,
                content=content,
                headers={"Idempotent-Replayed": "true"},
            )

        response = await call_next(request)

        if (
            response.status_code >= 500
            or response.status_code == 401  # expired session: replay after re-auth
            or response.status_code in (301, 302, 303, 307, 308)
        ):
            def _drop() -> None:
                with SessionLocal() as db:
                    db.query(IdempotencyKey).filter(
                        IdempotencyKey.company_id == company_id,
                        IdempotencyKey.key == key,
                    ).delete(synchronize_session=False)
                    db.commit()

            await run_in_threadpool(_drop)
            return response

        content_type = response.headers.get("content-type", "")
        if not content_type.startswith("application/json"):
            return response
        payload = await _collect_body(response)
        if payload is None:
            return response

        def _store() -> None:
            with SessionLocal() as db:
                stored = (
                    db.query(IdempotencyKey)
                    .filter(IdempotencyKey.company_id == company_id,
                            IdempotencyKey.key == key)
                    .one_or_none()
                )
                if stored is None:
                    return
                stored.response_status = response.status_code
                stored.response_body = payload.decode("utf-8", errors="replace")
                db.commit()

        await run_in_threadpool(_store)
        headers = dict(response.headers)
        headers.pop("content-length", None)
        return Response(
            content=payload,
            status_code=response.status_code,
            headers=headers,
        )
