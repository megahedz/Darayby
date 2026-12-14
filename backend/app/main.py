"""
ضرايبي API — Phase 4: real authentication.

Every /companies/{company_id}/... route now requires a valid Bearer token
AND membership in that specific company (via verify_company_access) —
spec §44/§6. /auth/register and /auth/login are open; POST /companies
requires login (creates the company AND makes the caller its owner).
"""
import json
import logging
import os
import re
import secrets
import sys
import threading
import time

# Render captures stdout through a pipe, so Python BLOCK-buffers it: every
# `print` in startup (the database diagnosis, the schema lines) would only show
# up once the process exits — which is why the deploy log jumped straight from
# "Waiting for application startup" to "No open ports detected" with no clue.
# Line buffering makes each startup line appear immediately.
logger = logging.getLogger("app.main")

try:  # pragma: no cover - depends on the host
    sys.stdout.reconfigure(line_buffering=True)
except Exception:  # pragma: no cover
    pass
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from typing import Optional

from fastapi import (
    FastAPI, APIRouter, Depends, HTTPException, Body, UploadFile, File, Query,
    BackgroundTasks, Request,
)
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from sqlalchemy import func
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy.orm import Session, undefer

from app.models.attachments import (
    Attachment, MAX_ATTACHMENT_BYTES, ALLOWED_CONTENT_TYPES,
)
from app.models.documents import DocumentStatus, SalesInvoice, PurchaseInvoice, Payment
from app.models.operations import (
    FinancialYear, FixedAsset, BankAccount, CashTransaction, BankTransaction,
)

from app.models.base import (
    Base, engine, schema_engine, SessionLocal, IS_POSTGRES, database_diagnostics,
)
from app.models import Company, Customer, Supplier, Product, Account
from app.models.company import (
    User, CompanyUser, SupportMessage, LoginAttempt, RefreshToken,
    TotpRecoveryCode,
)
from app.models.journal import JournalEntry, JournalEntryLine
from app.models.misc import AuditLog, AppSetting, PlatformAuditLog
from app.accounting.chart_of_accounts import seed_chart_of_accounts, ensure_company_accounts
from app.accounting.erp_chart import seed_erp_chart, legacy_mapping_markdown
from app.schema_upgrade import (
    ensure_schema_columns, ensure_indexes, end_stale_transactions, log_db_activity,
    product_description_available,
)
from app.accounting.engine import AccountingService, AccountingError
from app.accounting.transactions import (
    record_sale, record_purchase, record_customer_payment,
    record_supplier_payment, record_expense,
)
from app.accounting.statements import customer_statement, supplier_statement
from app.accounting.reports import (
    trial_balance, profit_and_loss, balance_sheet, party_ledger_balance,
    general_ledger, cash_flow, vat_report,
)
from app.accounting.detailed_reports import (
    sales_report, purchases_report, inventory_report, expense_report,
    sales_by_item, purchases_by_item,
)
from app.accounting.dashboard_stats import (
    inventory_purchases, low_stock_products, monthly_sales_series,
    period_purchases, top_selling_products, zero_cost_sold_products,
)
from app.accounting import stocktake as stocktake_service
from app.accounting.exports import (
    build_pdf, build_xlsx, EXPORTS, ExportError,
)
from app.accounting.exports import _balance_sheet_spec, _profit_loss_spec
from app.accounting.pdf import build_withholding_notice
from app.accounting.withholding import (
    kind_label as withholding_kind_label, WITHHOLDING_KINDS,
    withholding_allowed, withholding_blocked_reason, company_rates,
)
from app.accounting.backup import export_backup_file, restore_backup, RestoreError
from app.accounting.inventory import opening_stock_value
from app.models.inventory import create_product_row, Product
from app.models.accounts import SystemAccountCode
from app.auth.security import (
    hash_password, verify_password, create_access_token, SECRET_KEY,
    create_admin_session_token, ADMIN_SESSION_MINUTES,
    ACCESS_TOKEN_EXPIRE_MINUTES, REFRESH_TOKEN_DAYS,
    new_refresh_token, hash_refresh_token,
)
from app.auth.dependencies import (
    get_db, get_current_user, verify_company_access, RoleChecker, ROLE_PERMISSIONS,
    is_platform_admin, require_platform_admin, admin_denied,
    oauth2_scheme,
)
from app import support_delivery
from app import sync as sync_engine
from app.idempotency import install_idempotency
from app.auth import totp, second_factor
from fastapi import Response
from urllib.parse import quote

from contextlib import asynccontextmanager


@asynccontextmanager
async def lifespan(_app: FastAPI):
    """Patch 11: lifespan بدل on_event("startup") المهجور — نفس السلوك."""
    _on_startup()
    yield


IS_PRODUCTION = os.environ.get("HESABATAK_ENV") == "production"

# Patch 13: /docs و/redoc و/openapi.json بيوصفوا كل مسار وشكله — مفيدة في
# التطوير وخريطة جاهزة للمهاجم في الإنتاج. تتقفل تمامًا هناك، والاختبارات
# بتقرأ app.openapi() في نفس العملية (مش عبر HTTP) فتفضل شغالة.
app = FastAPI(
    title="ضرايبي API",
    lifespan=lifespan,
    docs_url=None if IS_PRODUCTION else "/docs",
    redoc_url=None if IS_PRODUCTION else "/redoc",
    openapi_url=None if IS_PRODUCTION else "/openapi.json",
)


@app.exception_handler(Exception)
async def _unhandled_exception_handler(request, exc):  # noqa: BLE001
    # لا تُظهر تفاصيل الـ traceback للمستخدم، لكن سجّلها للتشخيص.
    logger.exception("unhandled %s %s: %r", request.method, request.url.path, exc)
    from fastapi.responses import JSONResponse
    return JSONResponse(status_code=500, content={"detail": "خطأ داخلي في الخادم"})

# ----------------------------------------------------------- CORS (patch 2 §3)
# قائمة الأصول المسموح لها بالاتصال من المتصفح تُقرأ من ALLOWED_ORIGINS
# (مفصولة بفواصل). تطبيق الموبايل لا يحتاج CORS أصلًا (لا يرسل Origin)،
# وتطبيق الويب يُقدَّم من نفس نطاق الخادم — فالقائمة تخص أي واجهة منشورة
# على نطاق آخر فقط. الوضع التطويري يسمح بـ localhost تلقائيًا.
#
# ملاحظة أمنية مقصودة: غياب ALLOWED_ORIGINS في الإنتاج لا يوقف الإقلاع
# (المستخدم قد يفقد الوصول لحساباته بالكامل) — ولكن لا يُسمح حينها بأي
# أصل خارجي، ويُطبع تحذير واضح في سجل النشر.
def allowed_origins() -> list[str]:
    raw = os.environ.get("ALLOWED_ORIGINS", "")
    return [origin.strip().rstrip("/") for origin in raw.split(",") if origin.strip()]


ALLOWED_ORIGINS = allowed_origins()
if IS_PRODUCTION and not ALLOWED_ORIGINS:
    print(
        "[startup] ⚠️ ALLOWED_ORIGINS is not set: no browser origin outside "
        "this host may call the API. Set it on Render (comma separated), e.g. "
        "https://your-web-app.example"
    )

app.add_middleware(GZipMiddleware, minimum_size=500)
app.add_middleware(
    CORSMiddleware,
    allow_origins=ALLOWED_ORIGINS,
    # الوضع التطويري فقط: أي منفذ على هذا الجهاز (Flutter web dev server).
    allow_origin_regex=None if IS_PRODUCTION
    else r"https?://(localhost|127\.0\.0\.1)(:\d+)?",
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

# رؤوس أمان ثابتة على كل رد JSON (لا تُضاف لملفات الويب الثابتة ولا
# لملفات التصدير/النسخ التي ينزّلها المستخدم بـ content-type آخر).
_SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
    "Cache-Control": "no-store",
}


@app.middleware("http")
async def _security_headers(request, call_next):
    response = await call_next(request)
    if request.url.path.startswith("/static"):
        return response  # ملفات واجهة الويب نفسها — لا تُعامل كرد API
    content_type = response.headers.get("content-type", "")
    if content_type.startswith("application/json"):
        for name, value in _SECURITY_HEADERS.items():
            response.headers.setdefault(name, value)
    return response


# Patch 12 (Phase A): document-creating writes take an Idempotency-Key and
# replay the stored response on a retry — installed as middleware so no write
# endpoint needed to change. See app/idempotency.py.
install_idempotency(app)


from fastapi.exceptions import RequestValidationError  # noqa: E402
from starlette.exceptions import HTTPException as StarletteHTTPException  # noqa: E402
from fastapi.encoders import jsonable_encoder  # noqa: E402


@app.exception_handler(StarletteHTTPException)
async def _coded_http_error(request: Request, exc: StarletteHTTPException):
    """Keep every existing Arabic message, add a stable machine code.

    Offline-capable clients (the ones sending Idempotency-Key) also get the
    code inside the body so a queued operation can be parked as
    "محتاجة مراجعة" with its reason; older clients keep `{"detail": "..."}`.
    """
    from fastapi.responses import JSONResponse
    from app.errors import classify, code_label

    detail = exc.detail
    code = None
    if isinstance(detail, dict):
        code = detail.get("code")
        content = {"detail": detail}
    else:
        code = classify(str(detail), exc.status_code)
        content = {"detail": detail}
        if request.headers.get("idempotency-key"):
            content = {
                "detail": detail,
                "code": code,
                "code_label": code_label(code),
            }
    response = JSONResponse(
        status_code=exc.status_code, content=content, headers=exc.headers
    )
    if code:
        response.headers["X-Error-Code"] = code
    return response


@app.exception_handler(RequestValidationError)
async def _coded_validation_error(request: Request, exc: RequestValidationError):
    from fastapi.responses import JSONResponse

    content = {"detail": jsonable_encoder(exc.errors())}
    if request.headers.get("idempotency-key"):
        content["code"] = "validation_error"
    return JSONResponse(status_code=422, content=content)


@app.get("/health")
def health():
    """نقطة تهيئة خفيفة يستدعيها التطبيق فور فتحه لإيقاظ السيرفر النائم
    (Render free tier) قبل ما المستخدم يضغط تسجيل الدخول، وكذلك مراقبو
    التوفر. بترجع حالة واحدة بس: أي تفصيل عن البريد/واتساب/الأدمن كان
    بيقول للمهاجم إن اللوحة موجودة وإزاي البريد بيتبعت — انتقل إلى
    GET /admin/diagnostics خلف بوابة الأدمن.
    """
    return {"status": "ok"}


@app.get("/ready")
def ready():
    """فحص جاهزية شامل (SELECT 1 بمهلة 3 ثوانٍ) — للتشخيص اليدوي فقط.

    ما تستخدمهوش في المراقبة الدورية: كل نداء بيوقّظ قاعدة Neon المجانية
    بدون داعي؛ المراقبة على /health الخفيف.
    """
    from fastapi.responses import JSONResponse
    from sqlalchemy import text
    from app.models.base import engine, IS_POSTGRES

    ok = False
    try:
        with engine.connect() as conn:
            if IS_POSTGRES:
                conn.execute(text("SET statement_timeout = '3000'"))
            ok = conn.execute(text("SELECT 1")).scalar() == 1
    except Exception as e:  # noqa: BLE001 — 503 أوضح من traceback
        print(f"[ready] database check failed: {e!r}", flush=True)
    return JSONResponse(
        status_code=200 if ok else 503,
        content={"status": "ok" if ok else "unavailable", "db": ok},
    )


def _startup_prepare_schema() -> None:
    """create_all + the missing-column pass, bounded and NEVER fatal at boot.

    Both statements take table locks, and Postgres waits for such a lock
    forever by default. A previous deploy's backend that still holds the
    `products` lock then leaves this process in "Waiting for application
    startup" until Render's port scan times out, with no error in the log at
    all. So: bound every statement, and if the schema still cannot be
    upgraded keep booting (the port opens, the deploy succeeds) and finish
    the upgrade in the background a few seconds later.
    """
    from sqlalchemy import text
    # DDL runs on the direct (non-pooler) host: a pooled connection can sit on
    # a dead server-side connection and the ALTER then waits five minutes
    # before "SSL connection has been closed unexpectedly", with no lock held.
    ddl_engine = schema_engine()
    # Release abandoned idle-in-transaction sessions BEFORE taking our own
    # locks, so a killed deploy cannot block this one.
    if IS_POSTGRES:
        try:
            end_stale_transactions(ddl_engine)
        except Exception:  # noqa: BLE001 — تشخيص فقط، الإقلاع يكمل
            logger.debug("could not end stale transactions", exc_info=True)
    try:
        with ddl_engine.begin() as conn:
            if IS_POSTGRES:
                conn.execute(text("SET LOCAL lock_timeout = '5s'"))
                conn.execute(text("SET LOCAL statement_timeout = '60s'"))
                got = conn.execute(text("SELECT pg_try_advisory_lock(42424242)")).scalar()
                if not got:
                    print("[startup] schema: another instance is upgrading; skipping", flush=True)
                    return
            # create_all only creates missing TABLES — columns added to an
            # existing cloud table must be ALTERed in by hand, otherwise the
            # running Postgres schema silently lags behind the models (no
            # alembic in this project).
            Base.metadata.create_all(bind=conn)
        added = ensure_schema_columns(ddl_engine, attempts=2)
        if added:
            print(f"[startup] schema upgraded: {', '.join(added)}", flush=True)
        else:
            print("[startup] schema: up to date", flush=True)
        # Performance indexes (idempotent, autocommit).
        try:
            idx = ensure_indexes(ddl_engine)
            if idx:
                print(f"[startup] indexes ensured: {', '.join(idx)}", flush=True)
        except Exception as e:  # noqa: BLE001
            print(f"[startup] index pass failed: {e!r}", flush=True)
    except Exception as e:  # noqa: BLE001 - the deploy must not die here
        print(
            f"[startup] ⚠️ schema upgrade incomplete: {e!r} — booting anyway",
            flush=True,
        )
        # Show who holds the lock, end the sessions that sit idle inside a
        # transaction (a deploy killed mid-ALTER leaves one behind and every
        # later deploy then waits for it until the compute suspends), and try
        # the idempotent pass once more before leaving it to the background.
        if IS_POSTGRES:
            log_db_activity(ddl_engine)
            if end_stale_transactions(ddl_engine):
                try:
                    added = ensure_schema_columns(ddl_engine, attempts=2)
                    print(
                        "[startup] schema upgraded after ending stale "
                        f"transactions: {', '.join(added) or 'nothing missing'}",
                        flush=True,
                    )
                    return
                except Exception as retry_error:  # noqa: BLE001
                    print(
                        f"[startup] schema upgrade still failing: "
                        f"{retry_error!r}",
                        flush=True,
                    )
        _retry_schema_upgrade_in_background()


def _retry_schema_upgrade_in_background() -> None:
    """Finish the missing-column pass after the port is already open."""
    def _worker() -> None:
        for attempt in range(1, 121):
            time.sleep(5)
            try:
                added = ensure_schema_columns(schema_engine(), attempts=1)
                print(
                    f"[startup] background schema upgrade (attempt {attempt}) "
                    f"done: {', '.join(added) or 'nothing missing'}",
                    flush=True,
                )
                return
            except Exception as e:  # noqa: BLE001
                if attempt % 12 == 0:
                    print(
                        "[startup] background schema upgrade still blocked: "
                        f"{e!r}",
                        flush=True,
                    )

    threading.Thread(
        target=_worker, daemon=True, name="schema-upgrade"
    ).start()


def _require_cloud_postgres() -> None:
    # ARCHITECTURE (mandatory): production must run on cloud PostgreSQL.
    # The Render deployment sets HESABATAK_REQUIRE_POSTGRES=1 — the server
    # then REFUSES to boot on SQLite, so the "ephemeral disk" failure mode
    # (all accounting data lost on every redeploy) can never happen again.
    if os.environ.get("HESABATAK_REQUIRE_POSTGRES") == "1" and not IS_POSTGRES:
        raise RuntimeError(
            "DATABASE_URL must point to a cloud PostgreSQL database in production "
            "(postgresql://...). SQLite is not allowed as the source of truth. "
            + database_diagnostics()
        )


def _support_retry_loop() -> None:
    """إعادة محاولة تسليم رسائل «تواصل معنا» اللي فشلت — كل 5 دقائق.

    الرسالة بتفضل في الجدول بـ delivery_status=failed، والمهمة دي تعيد
    المحاولة من غير ما تعطّل الإقلاع ولا توقف أي طلب.
    """
    while True:
        try:
            sent = support_delivery.retry_failed_support_messages()
            if sent:
                print(f"[support] retry delivered {sent} message(s)", flush=True)
        except Exception as exc:  # noqa: BLE001
            print(f"[support] retry loop skipped: {exc.__class__.__name__}", flush=True)
        time.sleep(300)


def _require_field_encryption_key() -> None:
    """الإنتاج ما يقلعش بدون `APP_MASTER_KEY` — حتى لو مفيش صف مشفّر بعد.

    السبب: الإقلاع بمفتاح ناقص معناه إن أول كتابة لرقم قومي هتفشل وقتها
    (أو أسوأ: تُحفظ نصًا صريحًا لو الحماية اتخطّت). الفحص هنا بيحوّل الخطأ
    لرسالة نشر واضحة قبل ما السيرفر يفتح البورت.
    """
    if os.environ.get("HESABATAK_ENV") != "production":
        return
    from app import crypto as field_crypto

    try:
        kid = field_crypto.verify_master_key()
    except field_crypto.CryptoError as exc:
        raise RuntimeError(
            "APP_MASTER_KEY is required in production (field encryption): "
            f"{exc}"
        ) from exc
    print(f"[startup] field encryption ready (key_id={kid})", flush=True)


def _probe_encrypted_fields() -> None:
    """يتأكد إن القيم المشفّرة الموجودة بتتفك بالمفتاح الحالي.

    مفتاح غلط = كل شاشة فيها رقم قومي هتفشل. في الإنتاج بنرفض الإقلاع؛ في
    التطوير بنطبع تحذيرًا ونسيب السيرفر يشتغل.
    """
    from sqlalchemy import text

    from app import crypto as field_crypto
    from app.encrypted_fields import all_fields

    try:
        with engine.connect() as conn:
            for field in all_fields():
                # كل عمود لوحده: عمود لسه NUMERIC (قبل توسيع الإقلاع) بيرمي
                # خطأ مقارنة نصية، وده ما يمنعش فحص باقي الأعمدة.
                try:
                    row = conn.execute(
                        text(
                            f"SELECT {field.column} FROM {field.table} "
                            f"WHERE {field.column} LIKE 'enc:v1:%' LIMIT 1"
                        )
                    ).first()
                except Exception as exc:  # noqa: BLE001
                    conn.rollback()
                    print(
                        f"[startup] encryption probe skipped "
                        f"{field.table}.{field.column}: {exc!r}",
                        flush=True,
                    )
                    continue
                if row is None:
                    continue
                field_crypto.decrypt_value(
                    row[0], table=field.table, column=field.column
                )
        print("[startup] encrypted fields readable with the current key", flush=True)
    except field_crypto.DecryptError as exc:
        message = (
            "APP_MASTER_KEY does not match the encrypted values in the database: "
            f"{exc}"
        )
        if os.environ.get("HESABATAK_ENV") == "production":
            raise RuntimeError(message) from exc
        print(f"[startup] ⚠️ {message}", flush=True)
    except Exception as exc:  # noqa: BLE001 — مفيش مفتاح بعد/القاعدة لسه بتتجهّز
        print(f"[startup] encryption probe skipped: {exc!r}", flush=True)


def _on_startup():
    # Only environment checks run before the port opens — they touch no network.
    _require_cloud_postgres()
    _require_field_encryption_key()
    # One masked line in the deploy log stating exactly how the DB is configured
    # (set/correct scheme / not set / wrong scheme) — no credentials are printed.
    print(f"[startup] database: {database_diagnostics()}", flush=True)
    # NOTHING network-bound may run inside startup on Render. Its port scan
    # starts with the process, and a managed Postgres that is suspended or slow
    # (Neon suspends an idle compute) makes a single query wait for minutes —
    # the deploy then failed with "no open ports detected" while the log showed
    # no error at all. The port opens here; connecting, migrating and seeding
    # run in this background thread and may take as long as the database needs.
    if IS_POSTGRES:
        threading.Thread(
            target=_ensure_database_ready, daemon=True, name="db-bootstrap"
        ).start()
    else:
        # SQLite is local and instant: dev and the pytest suite keep the old
        # deterministic behaviour (tables exist before the first request).
        _ensure_database_ready()
    # مهمة دورية في الخلفية: إعادة محاولة تسليم رسائل «تواصل معنا» الفاشلة
    # (Patch 6) — btشتغل حتى لو الإعدادات لسه مش مضبوطة، وبتخرج بهدوء.
    threading.Thread(
        target=_support_retry_loop, daemon=True, name="support-retry"
    ).start()


def _ensure_database_ready() -> None:
    """Connect, migrate and seed the cloud database AFTER the port is open.

    Every step is logged with flush=True so the deploy log shows exactly how
    far the bootstrap got, while the process keeps serving /health.
    """
    _require_cloud_postgres()
    from sqlalchemy import text
    if IS_POSTGRES:
        # Fail fast with a clear message if the cloud DB is unreachable.
        # A sleeping/cold managed Postgres may drop the first connection;
        # retry a few times before declaring failure so a transient SSL reset
        # on a cold instance does not kill the whole deploy.
        last_exc = None
        for attempt in range(1, 11):
            try:
                with engine.connect() as conn:
                    conn.execute(text("SELECT 1"))
                last_exc = None
                print(
                    f"[startup] database reachable (attempt {attempt})",
                    flush=True,
                )
                break
            except Exception as e:
                last_exc = e
                print(
                    f"[startup] database connectivity attempt "
                    f"{attempt}/10 failed: {e!r}; retrying...",
                    flush=True,
                )
                time.sleep(2 * attempt)
        if last_exc is not None:
            # The API stays up and /health keeps answering: the deploy is
            # healthy, and the database is retried by the next restart once
            # its compute is awake again.
            print(
                "[startup] ❌ cannot reach the PostgreSQL database "
                f"(DATABASE_URL): {last_exc!r} — the service keeps running; "
                "restart it once the database answers",
                flush=True,
            )
            return
    # Bounded, non-fatal: a blocked ALTER must never keep the port closed.
    _startup_prepare_schema()
    # مفتاح غلط = القيم المشفّرة ما بتتفكش؛ رفض الإقلاع في الإنتاج أفضل من
    # خدمة بترجع أخطاء على كل شاشة فيها رقم قومي.
    _probe_encrypted_fields()
    # Back-fill ledger accounts that older companies were created before
    # (e.g. 1360/2160 for ضريبة الخصم) so get_account() can never miss them.
    try:
        with SessionLocal() as db:
            for (cid,) in db.query(Company.id).all():
                ensure_company_accounts(db, cid)
                # شجرة ERP (0.9.7): تُضاف/تُكمل لكل شركة — idempotent ولا تلمس
                # قيودًا ولا تحذف حسابات قديمة عليها حركة.
                seed_erp_chart(db, cid)
            # قوائم أكواد هيئة الضرائب (نوع السلعة/نموذج 41) — عامة وidempotent.
            from app.accounting.tax_returns import seed_lookups
            seed_lookups(db)
            db.commit()
    except Exception as e:  # pragma: no cover - never block boot on back-fill
        print(f"[startup] account back-fill skipped: {e}")
    # خريطة تحويل الحسابات القديمة (4 أرقام) إلى الجديدة (6 أرقام) — للمراجعة
    # فقط؛ لا ترحيل تلقائي. يُطبع الملخص في سجل النشر.
    try:
        with SessionLocal() as db:
            first = db.query(Company.id).order_by(Company.id).first()
            print("[startup] chart mapping (old -> new), review before migrating:")
            for line in legacy_mapping_markdown(db, first[0] if first else None).splitlines():
                if line.startswith("| ") and not line.startswith("| ---") and "الكود القديم" not in line:
                    print("  " + line.strip("|").strip().replace(" | ", " | "))
    except Exception as e:  # pragma: no cover
        print(f"[startup] chart mapping skipped: {e}")
    # Patch 12 (Phase A): every existing row needs a change_seq before a
    # cursor-based client can ever see it. Idempotent — a second run finds
    # nothing and costs one indexed query per entity.
    try:
        filled = sync_engine.backfill_change_seq()
        print(f"[startup] sync change_seq backfilled for {filled} rows", flush=True)
    except Exception as e:  # pragma: no cover - never block boot
        print(f"[startup] sync backfill skipped: {e!r}", flush=True)
    # Patch 11: تنظيف الحسابات المحذوفة مؤقتًا بعد 30 يوم (idempotent).
    try:
        from app.maintenance import run as run_retention_job
        print(f"[startup] retention job: {run_retention_job()}", flush=True)
    except Exception as e:  # pragma: no cover - never block boot
        print(f"[startup] retention job skipped: {e!r}", flush=True)
    # spec §78: never run with the placeholder secret except in explicit dev mode.
    if SECRET_KEY == "dev-only-insecure-key-change-me" and not os.environ.get("HESABATAK_ALLOW_DEV_SECRET"):
        raise RuntimeError(
            "HESABATAK_SECRET_KEY is not set. Set it to a real secret, or set "
            "HESABATAK_ALLOW_DEV_SECRET=1 to run with the insecure dev default (local testing only)."
        )


def _friendly_error(e: Exception, db: Session):
    db.rollback()
    from app.accounting.tax_returns import TaxReturnError
    from app.accounting.payroll import PayrollError
    if isinstance(e, (AccountingError, TaxReturnError, PayrollError)):
        raise HTTPException(400, str(e))
    raise HTTPException(400, "تعذر تنفيذ العملية. تأكد من صحة البيانات وحاول مرة أخرى.")


# ======================================================================
# AUTH — open routes, no token required to reach them.
# ======================================================================
auth_router = APIRouter(prefix="/auth", tags=["auth"])

# تحقق بسيط من صيغة البريد الإلكتروني: نص@نص.نطاق (بدون فراغات وبدون @ مزدوج).
_EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


# ------------------------------------------------- Patch 11: جلسات قصيرة + refresh
def _revoke_refresh_tokens(db: Session, user_id: int,
                           now: datetime | None = None,
                           family_id: str | None = None) -> int:
    """إلغاء كل توكنات التحديث للمستخدم (أو عائلة واحدة).

    بيُستدعى عند تغيير كلمة المرور، الخروج من كل الأجهزة، تغيير
    الإيميل/الموبايل، وإيقاف الحساب — يعني الجلسات القديمة ماتفضلش شغالة.
    """
    now = now or datetime.now(timezone.utc)
    query = db.query(RefreshToken).filter(
        RefreshToken.user_id == user_id, RefreshToken.revoked_at.is_(None)
    )
    if family_id is not None:
        query = query.filter(RefreshToken.family_id == family_id)
    return query.update({RefreshToken.revoked_at: now}, synchronize_session=False)


def _issue_session(db: Session, user: User, device_label: str | None = None) -> dict:
    """جلسة جديدة: access token قصير + refresh token مخزّن hashed."""
    raw = new_refresh_token()
    row = RefreshToken(
        user_id=user.id,
        token_hash=hash_refresh_token(raw),
        family_id=secrets.token_hex(16),
        device_label=(device_label or "").strip()[:80] or None,
        expires_at=datetime.now(timezone.utc) + timedelta(days=REFRESH_TOKEN_DAYS),
    )
    db.add(row)
    db.commit()
    return {
        "access_token": create_access_token(user_id=user.id),
        "refresh_token": raw,
        "token_type": "bearer",
        "expires_in": ACCESS_TOKEN_EXPIRE_MINUTES * 60,
        "refresh_expires_at": row.expires_at.isoformat(),
        "user_id": user.id,
    }


@auth_router.post("/register")
def register(full_name: str, phone: str, email: str, password: str,
             privacy_accepted: bool = True,
             background: BackgroundTasks = None,
             db: Session = Depends(get_db)):
    """إنشاء حساب: الشركة + المالك — الإيميل والموبايل إجباريين (Patch 7).

    الإيميل يجب التحقق منه بكود 6 أرقام؛ الموبايل يتحفظ كما هو بدون SMS.
    بيانات المالك للتواصل (إيميل/واتساب الاستلام) مش هنا خالص — متغيرات
    بيئة على Render فقط (شوف app/support_delivery.py).
    """
    # البريد الإجباري: يُطبَّع (أحرف صغيرة/بدون فراغات) ثم يُتحقق من صيغته.
    email = email.strip().lower()
    phone = phone.strip()
    if not privacy_accepted:
        raise HTTPException(400, "يجب الموافقة على سياسة الخصوصية.")
    if not _EMAIL_RE.match(email):
        raise HTTPException(400, "البريد الإلكتروني غير صالح. مثال: name@example.com")
    # سياسة كلمة مرور أقوى: 8 أحرف على الأقل وتحتوي حرفًا ورقمًا.
    if len(password) < 8 or not re.search(r"[A-Za-z]", password) or not re.search(r"\d", password):
        raise HTTPException(400, "كلمة المرور يجب أن تكون 8 أحرف على الأقل وتحتوي على حرف ورقم واحد على الأقل.")
    # Egyptian mobile: 11 digits starting with 010, 011, 012, or 015
    if not re.match(r'^01[0-5]\d{8}$', phone):
        raise HTTPException(400, "رقم الموبايل يجب أن يكون 11 رقماً يبدأ بـ 010 أو 011 أو 012 أو 015")
    # Patch 11: رسالة واحدة عامة — ما نكشفش هل الموبايل ولا الإيميل هو
    # المستخدم بالفعل (كان بيقول أي واحد فيهم).
    if (db.query(User).filter(User.phone == phone).one_or_none() is not None
            or db.query(User).filter(User.email == email).one_or_none() is not None):
        raise HTTPException(400, "البيانات دي مستخدمة بالفعل. جرّب تسجيل الدخول أو استخدم بيانات تانية.")
    import secrets
    from datetime import datetime, timedelta
    verification_code = str(secrets.randbelow(10**6)).zfill(6)
    user = User(full_name=full_name, phone=phone, email=email, password_hash=hash_password(password), email_verified=False, phone_verified=False, verification_code=verification_code, verification_code_expires=datetime.now(timezone.utc) + timedelta(minutes=15), verification_attempts=0, privacy_accepted_at=datetime.now(timezone.utc), privacy_policy_version=PRIVACY_POLICY_VERSION)
    db.add(user)
    db.commit()
    # كود التحقق يتسلّم بالإيميل في الخلفية (لو SMTP مضبوط على Render).
    # الرمز في الاستجابة موجه لصاحب الحساب فقط، وبيتوقف الاعتماد عليه
    # بمجرد ضبط SMTP.
    if background is not None:
        background.add_task(support_delivery.send_verification_code, email, verification_code)
    return _issue_session(db, user)


@auth_router.post("/login")
def login(form_data: OAuth2PasswordRequestForm = Depends(), request: Request = None, db: Session = Depends(get_db)):
    # OAuth2PasswordRequestForm's "username" field carries either the phone
    # or the email — both identify exactly one account.
    from app.models.company import LoginAttempt
    from datetime import datetime, timezone, timedelta
    identifier = (form_data.username or "").strip()
    identifier_lower = identifier.lower()
    ip_address = request.client.host if request else "0.0.0.0"
    # Check if there are too many failed attempts (5 within 15 min)
    attempt_count = db.query(LoginAttempt).filter(
        LoginAttempt.identifier == identifier_lower,
        LoginAttempt.success.is_(False),
        LoginAttempt.expires_at > datetime.now(timezone.utc)
    ).count()
    if attempt_count >= 5:
        raise HTTPException(429, "محاولات كتير غلط، حاول بعد 15 دقيقة")
    if "@" in identifier:
        user = db.query(User).filter(User.email == identifier.lower()).one_or_none()
    else:
        user = db.query(User).filter(User.phone == identifier).one_or_none()
    if (user is None or not user.is_active
            or not verify_password(form_data.password, user.password_hash)):
        # Record failed attempt
        db.add(LoginAttempt(identifier=identifier_lower, ip_address=ip_address, success=False,
                            expires_at=datetime.now(timezone.utc) + timedelta(minutes=15)))
        db.commit()
        raise HTTPException(401, "رقم الموبايل/الإيميل أو كلمة المرور غير صحيحة.")
    # Reset failed attempts on success
    db.query(LoginAttempt).filter(
        LoginAttempt.identifier == identifier_lower,
        LoginAttempt.success.is_(False)
    ).delete()
    db.commit()
    device_label = (request.headers.get("x-device-name") if request else None) or None
    return _issue_session(db, user, device_label)


@auth_router.post("/refresh")
def refresh_session(payload: dict = Body(...), db: Session = Depends(get_db)):
    """بدل access token منتهي بـ refresh token — مع rotation وكشف إعادة الاستخدام.

    * توكن صالح → يتلغى ويتصدر توكن جديد في نفس العائلة (rotation)؛
    * توكن مستخدم قبل كده (مشغول) → سرقة محتملة: نلغي العائلة كلها؛
    * توكن منتهي/غير موجود/مستخدم موقوف → 401 (العميل يسجّل الدخول).
    """
    now = datetime.now(timezone.utc)
    raw = str((payload or {}).get("refresh_token") or "").strip()
    invalid = HTTPException(401, "الجلسة انتهت. سجّل الدخول من جديد.")
    if not raw:
        raise invalid
    row = (db.query(RefreshToken)
           .filter(RefreshToken.token_hash == hash_refresh_token(raw))
           .one_or_none())
    if row is None:
        raise invalid
    user = (db.query(User)
            .filter(User.id == row.user_id, User.is_active.is_(True))
            .one_or_none())
    if user is None:
        raise invalid
    if row.revoked_at is not None:
        # إعادة استخدام توكن اتلغى: نفترض إنه اتسرق ونلغي العائلة كلها.
        _revoke_refresh_tokens(db, user.id, now=now, family_id=row.family_id)
        db.commit()
        raise invalid
    expires = row.expires_at
    if expires is not None and expires.tzinfo is None:
        expires = expires.replace(tzinfo=timezone.utc)
    if expires is None or now > expires:
        raise invalid
    row.revoked_at = now
    row.last_used_at = now
    new_raw = new_refresh_token()
    new_row = RefreshToken(
        user_id=user.id,
        token_hash=hash_refresh_token(new_raw),
        family_id=row.family_id,
        device_label=row.device_label,
        expires_at=now + timedelta(days=REFRESH_TOKEN_DAYS),
    )
    db.add(new_row)
    db.commit()
    return {
        "access_token": create_access_token(user_id=user.id),
        "refresh_token": new_raw,
        "token_type": "bearer",
        "expires_in": ACCESS_TOKEN_EXPIRE_MINUTES * 60,
        "refresh_expires_at": new_row.expires_at.isoformat(),
        "user_id": user.id,
    }


@auth_router.post("/logout")
def logout_session(payload: dict = Body(default={}), db: Session = Depends(get_db)):
    """تسجيل خروج الجهاز ده: إلغاء عائلة الـ refresh token (idempotent)."""
    raw = str((payload or {}).get("refresh_token") or "").strip()
    if raw:
        row = (db.query(RefreshToken)
               .filter(RefreshToken.token_hash == hash_refresh_token(raw))
               .one_or_none())
        if row is not None:
            _revoke_refresh_tokens(db, row.user_id, family_id=row.family_id)
            db.commit()
    return {"ok": True}

@auth_router.post("/verify-email")
def verify_email(code: str = Body(...), email: str = Body(...), request: Request = None,
                 current_user: User = Depends(get_current_user),
                 db: Session = Depends(get_db)):
    """تأكيد الإيميل بكود 6 أرقام — للتوكن الخاص بصاحب الحساب فقط.

    Patch 11 (أمان):
      * لازم Bearer token صاحب الإيميل نفسه — كود أي حساب تاني مرفوض؛
      * مفيش توكن جديد في الاستجابة؛
      * حد أقصى 5 تخمينات غلط للكود الحالي + 10 تخمينات غلط للإيميل في
        اليوم (بيتحسب في قاعدة البيانات وما بيتصفّرش عند إعادة الإرسال).
    """
    from datetime import datetime, timezone
    now = datetime.now(timezone.utc)
    email = email.strip().lower()
    generic_error = HTTPException(
        400, "رمز التحقق غير صحيح أو منتهي صلاحيته. اطلب كودًا جديدًا."
    )
    # التوكن لازم يخص نفس الإيميل — من غير كده أي حد يخمّن كود حساب غيره.
    if (current_user.email or "").strip().lower() != email:
        raise generic_error
    user = current_user
    ip_address = request.client.host if request else "0.0.0.0"
    # الحد اليومي لكل إيميل — مستقل عن الكود الحالي، وإعادة الإرسال ما
    # بتصفّرش العدّاد ده أبدًا.
    wrong_today = (
        db.query(LoginAttempt)
        .filter(LoginAttempt.identifier == f"vwrong:{email}",
                LoginAttempt.expires_at > now)
        .count()
    )
    if wrong_today >= _VERIFY_MAX_WRONG_PER_DAY:
        raise HTTPException(
            429, "محاولات تحقق كتير على البريد ده. حاول تاني بكرة أو تواصل مع الدعم."
        )
    if user.email_verified:
        raise HTTPException(400, "البريد الإلكتروني مُتحقق بالفعل.")
    if user.verification_code is None:
        raise generic_error
    # Check expiry (SQLite بيرجع naive وPostgres بيرجع aware — نوحّدهم UTC)
    expires = user.verification_code_expires
    if expires is not None and expires.tzinfo is None:
        expires = expires.replace(tzinfo=timezone.utc)
    if expires is None or now > expires:
        raise generic_error
    # 5 تخمينات غلط للكود الواحد — وبعدها لازم كود جديد.
    if user.verification_attempts >= _VERIFY_MAX_WRONG_PER_CODE:
        raise HTTPException(429, "تجاوزت الحد الأقصى من المحاولات. اطلب رمزًا جديدًا.")
    if code != user.verification_code:
        user.verification_attempts += 1
        # عدّاد يومي للإيميل كله (كل الأكواد) — الحد 10/يوم.
        db.add(LoginAttempt(
            identifier=f"vwrong:{email}", ip_address=ip_address, success=False,
            expires_at=_end_of_utc_day(now),
        ))
        db.commit()
        remaining = _VERIFY_MAX_WRONG_PER_DAY - (wrong_today + 1)
        if remaining <= 0:
            raise HTTPException(
                429, "محاولات تحقق كتير على البريد ده. حاول تاني بكرة أو تواصل مع الدعم."
            )
        raise HTTPException(400, "رمز التحقق غير صحيح.")
    # Success - no token returned for verify-email endpoint
    user.email_verified = True
    user.email_verified_at = now
    user.verification_code = None
    user.verification_code_expires = None
    user.verification_attempts = 0
    db.commit()
    return {"email": user.email, "phone": user.phone}


# ------------------------------------------------- Patch 11: حدود إعادة إرسال كود التحقق
# عدد أكواد في الساعة لكل إيميل + 60 ثانية بين كل إرسال + حد لكل IP،
# وكلها في قاعدة البيانات (تصمد بين العمليات وإعادة النشر).
_VERIFY_MAX_CODES_PER_HOUR = 3
_VERIFY_MAX_CODES_PER_IP_HOUR = 20
_VERIFY_COOLDOWN_SECONDS = 60
_VERIFY_MAX_WRONG_PER_CODE = 5
_VERIFY_MAX_WRONG_PER_DAY = 10
_VERIFY_GENERIC_RESEND = {
    "message": "لو الإيميل ده مسجّل عندنا ومحتاج تأكيد، هيوصلك كود جديد."
}


def _end_of_utc_day(now: datetime) -> datetime:
    """نهاية اليوم UTC — وقت انتهاء عدّاد التخمينات اليومي."""
    return (now + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)


@auth_router.post("/resend-verification")
def resend_verification(payload: object = Body(...), request: Request = None,
                        background: BackgroundTasks = None,
                        db: Session = Depends(get_db)):
    """إعادة إرسال كود التحقق — بحدود واضحة ورد عام.

    يقبل الشكلين: نص JSON مباشر "name@example.com" أو object {"email": ...}
    — التطبيق القديم بيبعت object وكان بياخد 422 قبل كده.

    Patch 11: 3 أكواد/ساعة لكل إيميل، 60 ثانية بين الإرسالين، 20/ساعة لكل
    IP، ورد واحد عام سواء الإيميل مسجّل أو لأ. إعادة الإرسال ما بتصفّرش
    عدّاد التخمينات الغلط اليومي.
    """
    from datetime import datetime, timezone
    now = datetime.now(timezone.utc)
    raw = payload if isinstance(payload, str) else (payload or {}).get("email")
    email = str(raw or "").strip().lower()
    if not email:
        raise HTTPException(422, "البريد الإلكتروني مطلوب.")
    ip_address = request.client.host if request else "0.0.0.0"
    # الحدود قبل أي بحث عن المستخدم — نفس الاستجابة للإيميل المعروف وغير المعروف.
    last_send = (
        db.query(LoginAttempt)
        .filter(LoginAttempt.identifier == f"vcode:{email}")
        .order_by(LoginAttempt.id.desc())
        .first()
    )
    if last_send is not None and last_send.created_at is not None:
        sent_at = last_send.created_at
        if sent_at.tzinfo is None:
            sent_at = sent_at.replace(tzinfo=timezone.utc)
        if (now - sent_at).total_seconds() < _VERIFY_COOLDOWN_SECONDS:
            raise HTTPException(429, "استنى دقيقة قبل ما تطلب كود جديد.")
    sends_this_hour = (
        db.query(LoginAttempt)
        .filter(LoginAttempt.identifier == f"vcode:{email}",
                LoginAttempt.expires_at > now)
        .count()
    )
    if sends_this_hour >= _VERIFY_MAX_CODES_PER_HOUR:
        raise HTTPException(429, "طلبت أكواد كتير — حاول بعد ساعة.")
    sends_from_ip = (
        db.query(LoginAttempt)
        .filter(LoginAttempt.identifier == f"vcodeip:{ip_address}",
                LoginAttempt.expires_at > now)
        .count()
    )
    if sends_from_ip >= _VERIFY_MAX_CODES_PER_IP_HOUR:
        raise HTTPException(429, "طلبات كتير من الشبكة دي — حاول بعد شوية.")
    db.add(LoginAttempt(identifier=f"vcode:{email}", ip_address=ip_address,
                        success=False, expires_at=now + timedelta(hours=1)))
    db.add(LoginAttempt(identifier=f"vcodeip:{ip_address}", ip_address=ip_address,
                        success=True, expires_at=now + timedelta(hours=1)))
    user = db.query(User).filter(User.email == email).one_or_none()
    verification_code = None
    if user is not None and not user.email_verified:
        import secrets
        verification_code = str(secrets.randbelow(10**6)).zfill(6)
        user.verification_code = verification_code
        user.verification_code_expires = now + timedelta(minutes=15)
        # كود جديد = 5 تخمينات جديدة له؛ العدّاد اليومي منفصل وما بيتلمسش.
        user.verification_attempts = 0
    db.commit()
    if verification_code is not None and background is not None:
        background.add_task(support_delivery.send_verification_code, email, verification_code)
    return dict(_VERIFY_GENERIC_RESEND)


@auth_router.post("/complete-profile")
def complete_profile(email: str, phone: str,
                     current_user: User = Depends(get_current_user),
                     background: BackgroundTasks = None,
                     db: Session = Depends(get_db)):
    """إكمال الحسابات القديمة (بدون إيميل) — مرة واحدة، من غير قفل الحساب."""
    email = email.strip().lower()
    phone = phone.strip()
    if not _EMAIL_RE.match(email):
        raise HTTPException(400, "البريد الإلكتروني غير صالح. مثال: name@example.com")
    if not re.match(r"^01[0-5]\d{8}$", phone):
        raise HTTPException(400, "رقم الموبايل يجب أن يكون 11 رقماً يبدأ بـ 010 أو 011 أو 012 أو 015")
    other = (db.query(User)
             .filter(User.email == email, User.id != current_user.id).one_or_none())
    if other is not None:
        raise HTTPException(400, "البريد الإلكتروني مستخدم بالفعل.")
    other = (db.query(User)
             .filter(User.phone == phone, User.id != current_user.id).one_or_none())
    if other is not None:
        raise HTTPException(400, "رقم الهاتف مستخدم بالفعل.")
    if current_user.email and current_user.email != email:
        raise HTTPException(400, "لا يمكن تغيير الإيميل المسجل مسبقاً؛ لإ changement الإيميل، يتطلب تدفق جديد: دخول بكلمة المرور، كود على الإيميل الجديد، ثم التفعيل.")
    if not current_user.email:
        import secrets
        from datetime import datetime, timedelta
        code = str(secrets.randbelow(10**6)).zfill(6)
        current_user.verification_code = code
        current_user.verification_code_expires = datetime.now(timezone.utc) + timedelta(minutes=15)
        current_user.verification_attempts = 0
        current_user.email_verified = False
        if background is not None:
            background.add_task(support_delivery.send_verification_code, email, code)
    changed_contact = (email != (current_user.email or "")) or (phone != (current_user.phone or ""))
    current_user.email = email
    current_user.phone = phone
    current_user.email_changed_at = datetime.now(timezone.utc)
    if changed_contact:
        # تغيير بيانات الدخول بيلغي كل الجلسات التانية.
        _revoke_refresh_tokens(db, current_user.id)
    db.commit()
    result = {"id": current_user.id, "email": current_user.email,
              "phone": current_user.phone,
              "email_verified": current_user.email_verified}
    if changed_contact:
        result.update(_issue_session(db, current_user))
    return result


# ------------------------------------------------------- 2FA اختياري (TOTP)
@auth_router.post("/2fa/setup")
def setup_2fa(current_user: User = Depends(get_current_user),
              db: Session = Depends(get_db)):
    """توليد مفتاح TOTP + otpauth URI — التفعيل بعد تأكيد كود واحد."""
    secret = totp.generate_secret()
    current_user.totp_secret = secret
    current_user.totp_enabled = False
    db.commit()
    return {
        "secret": secret,
        "otpauth_uri": totp.provisioning_uri(secret, current_user.email or ""),
    }


@auth_router.post("/2fa/enable")
def enable_2fa(code: str = Body(..., embed=True),
               current_user: User = Depends(get_current_user),
               db: Session = Depends(get_db)):
    if not current_user.totp_secret:
        raise HTTPException(400, "ابدأ إعداد المصادقة الثنائية أولاً.")
    if not totp.verify(current_user.totp_secret, code):
        raise HTTPException(400, "كود المصادقة غير صحيح.")
    current_user.totp_enabled = True
    # Patch 13: أكواد استرداد لمرة واحدة — الكود الخام بيترجع هنا فقط،
    # والقاعدة بتحتفظ بالـHMAC بس. من غيرها ضياع الموبايل = قفل دائم.
    codes = second_factor.replace_codes(db, current_user.id)
    db.commit()
    _account_audit(db, current_user, "2fa_enabled")
    return {"totp_enabled": True,
            "recovery_codes": codes,
            "recovery_codes_remaining": len(codes),
            "note": "المصادقة الثنائية أصبحت إلزامية لأدمن المنصة. "
                    "احفظ أكواد الاسترداد في مكان آمن — مش هتتعرض تاني."}


@auth_router.post("/2fa/disable")
def disable_2fa(password: str = Body(..., embed=True),
                current_user: User = Depends(get_current_user),
                db: Session = Depends(get_db)):
    if not verify_password(password, current_user.password_hash):
        raise HTTPException(400, "كلمة المرور غير صحيحة.")
    current_user.totp_enabled = False
    current_user.totp_secret = None
    # Patch 13: إيقاف 2FA بيمسح أكواد الاسترداد كمان — مش تفضل صالحة له.
    second_factor.wipe_codes(db, current_user.id)
    db.commit()
    _account_audit(db, current_user, "2fa_disabled")
    return {"totp_enabled": False}


@auth_router.post("/2fa/recovery-codes/regenerate")
def regenerate_recovery_codes(password: str = Body(..., embed=True),
                              code: str = Body(..., embed=True),
                              current_user: User = Depends(get_current_user),
                              db: Session = Depends(get_db)):
    """أكواد استرداد جديدة: كلمة المرور + كود TOTP حالي؛ القديمة تتلغي.

    الكود الخام بيترجع مرة واحدة بس في الرد.
    """
    if not current_user.totp_enabled or not current_user.totp_secret:
        raise HTTPException(400, "المصادقة الثنائية غير مفعّلة.")
    if not verify_password(password, current_user.password_hash):
        raise HTTPException(400, "كلمة المرور غير صحيحة.")
    if not totp.verify(current_user.totp_secret, code):
        raise HTTPException(400, "كود المصادقة غير صحيح.")
    codes = second_factor.replace_codes(db, current_user.id)
    db.commit()
    _account_audit(db, current_user, "recovery_codes_regenerated")
    return {"recovery_codes": codes, "recovery_codes_remaining": len(codes)}


@auth_router.get("/me")
def me(current_user: User = Depends(get_current_user),
       db: Session = Depends(get_db)):
    created = current_user.created_at
    if created is not None and created.tzinfo is None:
        created = created.replace(tzinfo=timezone.utc)
    return {"id": current_user.id, "full_name": current_user.full_name, "phone": current_user.phone,
            "email": current_user.email,
            "email_verified": bool(current_user.email_verified),
            "phone_verified": bool(current_user.phone_verified),
            "privacy_accepted": bool(current_user.privacy_accepted_at),
            "privacy_policy_version": current_user.privacy_policy_version,
            "totp_enabled": bool(current_user.totp_enabled),
            # Patch 13: كام كود استرداد لسه ما استُخدمش (للـUI).
            "recovery_codes_remaining": (
                second_factor.remaining(db, current_user.id)
                if current_user.totp_enabled else 0),
            "is_platform_admin": is_platform_admin(current_user),
            # Patch 10 — شاشة «حسابي» بتعرض تاريخ التسجيل.
            "created_at": created.isoformat() if created else None}


# ------------------------------------------------- «حسابي» (Patch 10)
# اسم العرض مش بيانات دخول: الدخول يفضل بالموبايل أو الإيميل.
def _looks_like_contact(value: str) -> bool:
    """اسم يشبه إيميل أو رقم موبايل — مرفوض كاسم عرض."""
    if "@" in value:
        return True
    digits = re.sub(r"[\s\-\+]+", "", value)
    return bool(digits.isdigit() and len(digits) >= 7)


def _password_policy_error(password: str) -> str | None:
    """نفس سياسة التسجيل + رفض كلمات المرور الشائعة."""
    if len(password) < 8:
        return "كلمة المرور يجب أن تكون 8 أحرف على الأقل."
    if not re.search(r"[A-Za-z]", password) or not re.search(r"\d", password):
        return "كلمة المرور يجب أن تحتوي على حرف ورقم واحد على الأقل."
    common = {"12345678", "123456789", "1234567890", "password", "passw0rd",
              "qwerty123", "11111111", "123123123", "abc12345", "admin1234"}
    if password.strip().lower() in common:
        return "كلمة المرور دي شائعة جدًا وسهلة التخمين. اختر كلمة أقوى."
    return None


def _account_audit(db: Session, user: User, action: str, detail: str | None = None) -> None:
    """سطر تدقيق لفعل على الحساب نفسه — في شركة المستخدم الأولى إن وجدت."""
    try:
        membership = (db.query(CompanyUser)
                      .filter(CompanyUser.user_id == user.id).first())
        if membership is None:
            return
        db.add(AuditLog(company_id=membership.company_id, user_id=user.id,
                        action=action, entity_type="user", entity_id=user.id,
                        new_value=detail))
        db.commit()
    except Exception:  # noqa: BLE001 — السجل ما يمنعش العملية
        db.rollback()


@auth_router.patch("/profile")
def update_profile(full_name: str = Body(..., embed=True),
                   current_user: User = Depends(get_current_user),
                   db: Session = Depends(get_db)):
    """تغيير اسم العرض فقط (2–60 حرف، مش إيميل/موبايل)."""
    name = " ".join((full_name or "").split())
    if len(name) < 2:
        raise HTTPException(400, "الاسم لازم يكون حرفين على الأقل.")
    if len(name) > 60:
        raise HTTPException(400, "الاسم طويل أوي — 60 حرف كحد أقصى.")
    if _looks_like_contact(name):
        raise HTTPException(400, "اكتب اسمك الحقيقي، مش إيميل أو رقم موبايل.")
    current_user.full_name = name
    db.commit()
    _account_audit(db, current_user, "update_profile", name)
    return {"id": current_user.id, "full_name": current_user.full_name}


@auth_router.post("/change-password")
def change_password(current_password: str = Body(...),
                    new_password: str = Body(...),
                    current_user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)):
    """تغيير كلمة المرور: يتطلب الحالية، يطبّق السياسة، ويُلغي كل التوكنات
    الأقدم من اللحظة دي — مع إرجاع توكن جديد للجهاز الحالي."""
    from app.models.company import LoginAttempt
    identifier = f"pwchange:{current_user.id}"
    now = datetime.now(timezone.utc)
    failed = db.query(LoginAttempt).filter(
        LoginAttempt.identifier == identifier,
        LoginAttempt.success.is_(False),
        LoginAttempt.expires_at > now,
    ).count()
    if failed >= 5:
        raise HTTPException(429, "محاولات كتير غلط، حاول بعد 15 دقيقة")
    if not verify_password(current_password, current_user.password_hash):
        db.add(LoginAttempt(identifier=identifier, ip_address="account",
                            success=False, expires_at=now + timedelta(minutes=15)))
        db.commit()
        raise HTTPException(400, "كلمة المرور الحالية غير صحيحة.")
    db.query(LoginAttempt).filter(
        LoginAttempt.identifier == identifier,
        LoginAttempt.success.is_(False),
    ).delete()
    db.commit()
    policy_error = _password_policy_error(new_password)
    if policy_error:
        raise HTTPException(400, policy_error)
    if verify_password(new_password, current_user.password_hash):
        raise HTTPException(400, "كلمة المرور الجديدة لازم تكون مختلفة عن القديمة.")
    if new_password.strip().lower() in {(current_user.phone or "").lower(),
                                        (current_user.email or "").lower()}:
        raise HTTPException(400, "ما تستخدمش رقم الموبايل أو الإيميل ككلمة مرور.")
    current_user.password_hash = hash_password(new_password)
    current_user.password_changed_at = now
    # كل جلسات الأجهزة التانية بتتلغي (refresh tokens)، والجهاز الحالي
    # بياخد جلسة جديدة.
    _revoke_refresh_tokens(db, current_user.id, now=now)
    db.commit()
    session = _issue_session(db, current_user)
    _account_audit(db, current_user, "change_password")
    return {**session, "password_changed_at": now.isoformat()}


@auth_router.post("/logout-all")
def logout_all(current_user: User = Depends(get_current_user),
               db: Session = Depends(get_db)):
    """تسجيل الخروج من كل الأجهزة: إلغاء كل توكن أقدم من دلوقتي،
    وإرجاع توكن جديد للجهاز الحالي عشان ما يخرجش هو نفسه."""
    now = datetime.now(timezone.utc)
    current_user.sessions_revoked_at = now
    _revoke_refresh_tokens(db, current_user.id, now=now)
    db.commit()
    session = _issue_session(db, current_user)
    _account_audit(db, current_user, "logout_all")
    return {**session, "sessions_revoked_at": now.isoformat()}


# اختبار ربط البريد: رسالة تجريبية على إيميل صاحب الحساب نفسه، ورد Brevo
# بيرجع في الاستجابة — من غير ما حد يفتح لوحة Render ولا اللوج.
_EMAIL_TEST_AT: dict[int, float] = {}
_EMAIL_TEST_LOCK = threading.Lock()


@auth_router.post("/email-test")
def email_test(current_user: User = Depends(get_current_user)):
    """بيبعت رسالة تجريبية لإيميل الحساب ويرجّع رد Brevo (نجح/رفض والسبب).

    استخدامه: من التطبيق أو curl بـ token — بيرجّع `ok` و`detail`. والرد
    في الاستجابة مش فيه أي مفتاح، ورسالة واحدة كل دقيقة لكل مستخدم.
    """
    now = time.time()
    with _EMAIL_TEST_LOCK:
        last = _EMAIL_TEST_AT.get(current_user.id, 0.0)
        if now - last < 60:
            raise HTTPException(429, "استنى دقيقة قبل محاولة تانية.")
        _EMAIL_TEST_AT[current_user.id] = now
    ok, detail = support_delivery.send_email_result(
        current_user.email,
        "[ضرايبي] رسالة اختبار البريد",
        "لو وصلتك الرسالة دي، ربط البريد شغال.\n",
    )
    channel = ("brevo-api" if support_delivery._env("BREVO_API_KEY")
               else ("smtp" if support_delivery._env("SMTP_HOST") else "none"))
    return {"ok": ok, "detail": detail, "to": current_user.email, "channel": channel}


# ======================================================================
# COMPANIES — creating a company requires login; listing "my companies" too.
# ======================================================================
companies_router = APIRouter(prefix="/companies", tags=["companies"])

# البند 17: كل حساب يقدر يملك لحد 5 شركات. الحد على دور المالك فقط —
# عضو محاسب في شركات تانية لا يُحسب عليه.
MAX_COMPANIES_PER_OWNER = 5


@companies_router.post("")
def create_company(name: str, business_type: str = "عام", current_user: User = Depends(get_current_user),
                    db: Session = Depends(get_db)):
    clean_name = (name or "").strip()
    if not clean_name:
        raise HTTPException(400, "اسم الشركة مطلوب.")
    if len(clean_name) > 200:
        raise HTTPException(400, "اسم الشركة أطول من 200 حرف.")
    owned = (db.query(CompanyUser)
             .filter(CompanyUser.user_id == current_user.id,
                     CompanyUser.role == "owner")
             .count())
    if owned >= MAX_COMPANIES_PER_OWNER:
        raise HTTPException(
            422,
            f"وصلت للحد الأقصى: {MAX_COMPANIES_PER_OWNER} شركات لكل حساب. "
            "الحد بيشمل الشركات اللي أنت مالكها فقط.",
        )
    name = clean_name
    business_type = (business_type or "عام").strip() or "عام"
    company = Company(name=name, business_type=business_type, currency="EGP")
    db.add(company)
    db.flush()
    seed_chart_of_accounts(db, company.id)
    seed_erp_chart(db, company.id)
    db.add(CompanyUser(company_id=company.id, user_id=current_user.id, role="owner"))
    _ensure_current_financial_year(db, company.id)
    # Patch 12: the company row is part of the sync snapshot; it needs a
    # sequence before the row exists (before_flush cannot see its id yet).
    company.change_seq = sync_engine.allocate_seq(db, company.id, 1)
    db.commit()
    return {"id": company.id, "name": company.name}


def _fy_bounds(start_month: int, today: date) -> tuple[date, date]:
    """Fiscal-year bounds for the year that contains `today`, given the
    company's start month (e.g. start_month=1 → Jan 1..Dec 31)."""
    year = today.year
    start = date(year, start_month, 1)
    if start > today:
        start = date(year - 1, start_month, 1)
    end_year = start.year + 1
    end = date(end_year, start_month, 1) - timedelta(days=1)
    return start, end


def _ensure_current_financial_year(db: Session, company_id: int) -> FinancialYear:
    """Create the current fiscal year row if it doesn't exist (idempotent).
    Also used lazily by the /fiscal-years endpoint for companies created
    before this table existed."""
    company = db.query(Company).filter(Company.id == company_id).one()
    start, end = _fy_bounds(company.fiscal_year_start_month, date.today())
    fy = (db.query(FinancialYear)
          .filter(FinancialYear.company_id == company_id, FinancialYear.start_date == start)
          .one_or_none())
    if fy is None:
        fy = FinancialYear(company_id=company_id, name=str(start.year),
                           start_date=start, end_date=end)
        db.add(fy)
        db.flush()
    return fy


@companies_router.get("")
def list_my_companies(current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    memberships = db.query(CompanyUser).filter(CompanyUser.user_id == current_user.id).all()
    companies = db.query(Company).filter(Company.id.in_([m.company_id for m in memberships])).all()
    roles = {m.company_id: m.role for m in memberships}
    # role للعميل عشان يعدّ الشركات اللي هو مالكها ويعطّل «شركة جديدة» عند الحد.
    return [{"id": c.id, "name": c.name, "role": roles.get(c.id, "staff")}
            for c in companies]


# ======================================================================
# EVERYTHING BELOW is scoped to one company and requires BOTH a valid
# token AND membership in that company (verify_company_access checks
# both — see app/auth/dependencies.py).
# ======================================================================
scoped = APIRouter(prefix="/companies/{company_id}", dependencies=[Depends(verify_company_access)])

# Support messages endpoint (scoped)
@scoped.post("/support/messages")
def create_support_message(
    company_id: int,
    topic: str,
    message: str,
    reply_channel: str = "email",
    reply_contact: str = None,
    app_version: str = None,
    platform: str = None,
    background: BackgroundTasks = None,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)):
    """رسالة «تواصل معنا».

    التطبيق يستدعي المسار ده فقط — بيانات المالك للاستلام (إيميل/واتساب)
    مش في الكود ولا في الريبو ولا في الاستجابة؛ التسليم في الخلفية
    (app/support_delivery.py) بعد تخزين الرسالة هنا.
    """
    message = (message or "").strip()
    if not message or len(message) < 10 or len(message) > 1500:
        raise HTTPException(400, "الرسالة يجب أن تكون بين 10 و 1500 حرف.")
    if topic not in ("inquiry", "problem", "suggestion", "service_training", "other"):
        raise HTTPException(400, "الموضوع غير صالح.")
    if reply_channel not in ("email", "whatsapp"):
        raise HTTPException(400, "قناة الرد غير صالحة.")
    reply_contact = (reply_contact or "").strip()[:150] or None
    if not reply_contact:
        raise HTTPException(400, "بيانات الرد مطلوبة (إيميل أو واتساب).")
    if reply_channel == "email" and not _EMAIL_RE.match(reply_contact.lower()):
        raise HTTPException(400, "صيغة الإيميل غير صحيحة.")
    if reply_channel == "whatsapp" and not re.match(r"^01[0-5]\d{8}$", reply_contact):
        raise HTTPException(400, "رقم الموبايل يجب أن يكون 11 رقماً يبدأ بـ 010 أو 011 أو 012 أو 015")
    rate_error = support_delivery.support_rate_limit_error(db, current_user.id)
    if rate_error:
        raise HTTPException(429, rate_error)
    if support_delivery.is_duplicate_message(db, current_user.id, message):
        raise HTTPException(400, "الرسالة دي اتبعتت قبل شوية — استنى دقيقة وجرّب تاني.")
    support_msg = SupportMessage(
        user_id=current_user.id,
        company_id=company_id,
        topic=topic,
        message=message,
        reply_channel=reply_channel,
        reply_contact=reply_contact,
        status="new",
        delivery_status="pending",
        app_version=(app_version or "")[:50] or None,
        platform=(platform or "")[:50] or None,
    )
    db.add(support_msg)
    db.commit()
    # التسليم في الخلفية بعد الرد — الطلب ما بيستناش SMTP.
    if background is not None:
        background.add_task(support_delivery.deliver_in_new_session, support_msg.id)
    return {"id": support_msg.id, "status": "created",
            "delivery_status": support_msg.delivery_status}


# ---------------------------------------------------------------- settings
def _inventory_value(db: Session, company_id: int) -> Decimal:
    """قيمة المخزون الحالية (كمية × متوسط تكلفة) — للعرض في تأكيد الإيقاف."""
    from app.models.inventory import Product
    rows = db.query(Product).filter(Product.company_id == company_id).all()
    return sum((Decimal(str(p.current_stock or 0)) * Decimal(str(p.purchase_price or 0))
                for p in rows), Decimal("0.00")).quantize(Decimal("0.01"))


@scoped.get("/settings")
def get_settings(company_id: int, db: Session = Depends(get_db)):
    """spec §57/§61: VAT / inventory / fiscal-year config drives what the UI shows."""
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    if company is None:
        raise HTTPException(404, "الشركة غير موجودة.")
    return {
        "id": company.id, "name": company.name, "business_type": company.business_type,
        "currency": company.currency, "fiscal_year_start_month": company.fiscal_year_start_month,
        "vat_registered": bool(company.vat_registered),
        "vat_enabled": bool(company.vat_enabled), "vat_rate": str(company.vat_rate),
        "inventory_enabled": bool(company.inventory_enabled),
        "catalog_mode": bool(company.catalog_mode),
        # قيمة المخزون الحالية — تظهر في تأكيد إيقاف المخزون (البند 20-5).
        "inventory_value": str(_inventory_value(db, company_id)),
        "tax_card_no": company.tax_card_no,
        "withholding_enabled": bool(company.withholding_enabled),
        "vat_filing_frequency": company.vat_filing_frequency or "monthly",
        "quarterly_vat": (company.vat_filing_frequency or "monthly") == "quarterly",
        "income_tax_amendments_2025": bool(company.income_tax_amendments_2025),
        # الاسم التجاري في الواجهة: «مشترك في نظام التسهيلات».
        "facilitation_subscribed": bool(company.income_tax_amendments_2025),
        "facilitation_form8_obtained": bool(company.facilitation_form8_obtained),
        "facilitation_form8_no": company.facilitation_form8_no,
        "facilitation_form8_date": (company.facilitation_form8_date.isoformat()
                                     if company.facilitation_form8_date else None),
        "advance_payments_regime": bool(company.advance_payments_regime),
        # الاستثناءات بتوقف الخصم على المبيعات فقط؛ المشتريات شغالة دايمًا.
        "withholding_allowed": withholding_allowed(company, "sale"),
        "withholding_allowed_sales": withholding_allowed(company, "sale"),
        "withholding_allowed_purchases": withholding_allowed(company, "purchase"),
        "withholding_blocked_reason": withholding_blocked_reason(company, "sale"),
    }


@scoped.post("/settings")
def update_settings(
    company_id: int,
    vat_registered: Optional[bool] = None,
    vat_enabled: Optional[bool] = None,
    vat_rate: Optional[Decimal] = None,
    inventory_enabled: Optional[bool] = None,
    catalog_mode: Optional[bool] = None,
    confirm_inventory_off: bool = False,
    fiscal_year_start_month: Optional[int] = None,
    name: Optional[str] = None,
    business_type: Optional[str] = None,
    tax_card_no: Optional[str] = None,
    withholding_enabled: Optional[bool] = None,
    vat_filing_frequency: Optional[str] = None,
    income_tax_amendments_2025: Optional[bool] = None,
    facilitation_form8_obtained: Optional[bool] = None,
    facilitation_form8_no: Optional[str] = None,
    facilitation_form8_date: Optional[date] = None,
    advance_payments_regime: Optional[bool] = None,
    membership: CompanyUser = Depends(RoleChecker("manage_settings")),
    db: Session = Depends(get_db)):
    """Partial update — only the fields the caller sends change.

    البند 4: دورية ض.ق.م + تعديلات 2025 + نموذج 8 تيسيرات + نظام الدفعات.
    القيم دي بتتحكم في السلوك بس — التطبيق ما يستنتجش حكم قانوني لوحده،
    والمالك هو المسؤول عن اختيارها (تحت كل خيار نص «راجع المحاسب»).
    """
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    if company is None:
        raise HTTPException(404, "الشركة غير موجودة.")
    if name is not None and name.strip():
        company.name = name.strip()
    if business_type is not None:
        company.business_type = business_type
    if tax_card_no is not None:
        # البطاقة الضريبية تُطبع في إشعار/شهادة الخصم — تُقبل فارغة لمسحها.
        company.tax_card_no = tax_card_no.strip()[:50] or None
    if fiscal_year_start_month is not None:
        if not 1 <= fiscal_year_start_month <= 12:
            raise HTTPException(400, "شهر بداية السنة المالية يجب أن يكون بين 1 و 12.")
        company.fiscal_year_start_month = fiscal_year_start_month
    if vat_rate is not None:
        if not (Decimal("0") <= vat_rate <= Decimal("100")):
            raise HTTPException(400, "نسبة ضريبة القيمة المضافة يجب أن تكون بين 0 و 100.")
        company.vat_rate = vat_rate
    # مفتاح «تفعيل المخزون» هو عكس «وضع الأصناف» (البند 20-5).
    # الإيقاف بيقفل المخزون بس — الأصناف والحركات والقيود كلها تفضل زي ما هي.
    if inventory_enabled is None and catalog_mode is not None:
        inventory_enabled = not catalog_mode
    if inventory_enabled is not None:
        if inventory_enabled:
            company.inventory_enabled = True
            company.catalog_mode = False
        else:
            value = _inventory_value(db, company_id)
            if value > 0 and not confirm_inventory_off:
                raise HTTPException(
                    422,
                    f"عندك مخزون بقيمة {value} ج.م. إيقاف المخزون مش بيمسح أي "
                    "حركة أو قيد، بس الأرصدة مش هتظهر في القوائم والتقارير. "
                    "لو متأكد، أعد المحاولة مع تأكيد الإيقاف.",
                )
            company.inventory_enabled = False
            company.catalog_mode = True
    elif catalog_mode is not None:
        company.catalog_mode = catalog_mode
    # ------------------------------------------------------------------
    # ترابط الإعدادات الضريبية: نتفحص التركيبة النهائية كلها قبل الحفظ،
    # عشان الـ API ما يقبلش حالة متعارضة حتى لو الواجهة خفِتها.
    # ------------------------------------------------------------------
    target_registered = (bool(company.vat_registered) if vat_registered is None
                         else bool(vat_registered))
    target_amendments = (bool(company.income_tax_amendments_2025)
                         if income_tax_amendments_2025 is None
                         else bool(income_tax_amendments_2025))
    target_form8 = (bool(company.facilitation_form8_obtained)
                    if facilitation_form8_obtained is None
                    else bool(facilitation_form8_obtained))
    target_advance = (bool(company.advance_payments_regime)
                      if advance_payments_regime is None
                      else bool(advance_payments_regime))
    target_frequency = company.vat_filing_frequency or "monthly"
    if vat_filing_frequency is not None:
        frequency = (vat_filing_frequency or "").strip()
        if frequency not in ("monthly", "quarterly"):
            raise HTTPException(400, "دورية الإقرار: شهري أو ربع سنوي فقط.")
        target_frequency = frequency

    # نموذج 8 متاح لمشتركي نظام التسهيلات فقط — ممنوع تفعيله بدون اشتراك.
    # إلغاء الاشتراك بعد كده بيرفع العلامة تلقائيًا (سلوك قديم محفوظ).
    if facilitation_form8_obtained is True and not target_amendments:
        raise HTTPException(
            422,
            "نموذج 8 تيسيرات متاح لمشتركي نظام التسهيلات الضريبية فقط.",
        )
    # إلغاء التسهيلات يرفع علامة نموذج 8؛ الرقم والتاريخ بيفضلوا محفوظين.
    if not target_amendments:
        target_form8 = False
    # الشركة مش مسجلة في ض.ق.م: مفيش إقرار ربع سنوي أصلًا.
    if not target_registered and vat_filing_frequency is None:
        target_frequency = "monthly"
    # تفعيل التسهيلات لشركة مسجلة → ض.ق.م ربع سنوي تلقائيًا (أول تفعيل بس).
    if (target_amendments and not bool(company.income_tax_amendments_2025)
            and target_registered and vat_filing_frequency is None):
        target_frequency = "quarterly"
    # نموذج 8 يوقف الخصم على التحصيل من العملاء ويقفل نظام الدفعات، لكن
    # سداد الموردين بيفضل بيخصم عادي — فلاج الخصم العام يفضل زي ما هو.
    if target_form8:
        if advance_payments_regime is True:
            raise HTTPException(
                422, "نظام الدفعات لا ينطبق لأنك استخرجت نموذج 8 تيسيرات.")
        target_advance = False
    # نظام الدفعات ونظام التسهيلات ما يجتمعوش في أي اتجاه.
    if target_advance and target_amendments:
        raise HTTPException(
            422,
            "نظام الدفعات لا ينطبق مع نظام التسهيلات الضريبية — اختَر واحدًا.",
        )
    # الربع سنوي لشركة غير مسجلة في ض.ق.م مرفوض.
    if target_frequency == "quarterly" and not target_registered:
        raise HTTPException(
            422,
            "الإقرار الربع سنوي لض.ق.م متاح للشركات المسجلة في ضريبة "
            "القيمة المضافة فقط.",
        )

    if withholding_enabled is not None:
        company.withholding_enabled = withholding_enabled
    if vat_registered is not None:
        company.vat_registered = target_registered
        # التسجيل بيفعّل ض.ق.م افتراضيًا لو العميل ما بعتش قيمة صريحة.
        if target_registered and vat_enabled is None:
            company.vat_enabled = True
    if vat_enabled is not None:
        company.vat_enabled = vat_enabled
    if target_frequency != (company.vat_filing_frequency or "monthly"):
        # تغيير الدورية وفيه فترة مقفولة: نرفض بدل ما أقفال قديمة تبقى
        # بلا معنى. بفتح الفترات القديمة الأول من شاشة الإقرارات.
        from app.models.tax import TaxPeriodLock
        locked_rows = (
            db.query(TaxPeriodLock.period)
            .filter(TaxPeriodLock.company_id == company_id,
                    TaxPeriodLock.return_key.in_(("vat-sales", "vat-purchases")),
                    TaxPeriodLock.status == "submitted")
            .all()
        )
        locked = sorted({p for (p,) in locked_rows})
        if locked:
            raise HTTPException(
                400,
                f"الفترة {locked[0]} مقفولة بعد التقديم — افتحها قبل تغيير "
                "دورية الإقرار.",
            )
        company.vat_filing_frequency = target_frequency
    if income_tax_amendments_2025 is not None:
        company.income_tax_amendments_2025 = target_amendments
    company.facilitation_form8_obtained = target_form8
    if facilitation_form8_no is not None:
        company.facilitation_form8_no = facilitation_form8_no.strip()[:50] or None
    if facilitation_form8_date is not None:
        company.facilitation_form8_date = facilitation_form8_date
    company.advance_payments_regime = target_advance
    db.commit()
    return get_settings(company_id, db)


# ------------------------------------------------- offline sync (Patch 12 Phase A)
@scoped.get("/sync/pull")
def offline_sync_pull(
    company_id: int,
    cursor: str = "0",
    limit: int = 100,
    include_reports: bool = True,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    """Delta download for the on-device database.

    `cursor` is the `next_cursor` of the previous response (or "0" for the
    first, full snapshot). Rows arrive per entity, nested children included
    (invoice lines, payroll lines…), ordered by the company-wide change
    sequence. Tombstones are ordinary rows carrying `deleted_at` or a
    cancelled status — never hard deletes. Payroll and national IDs are only
    returned to owner/accountant, and masked otherwise; `data_entry`/`staff`
    never receive payroll or withholding rows.
    """
    try:
        cursor_value = int(cursor or 0)
    except (TypeError, ValueError):
        raise HTTPException(
            400, "مؤشر المزامنة غير صالح — ابعت next_cursor كما وصلك من السيرفر."
        )
    if cursor_value < 0:
        raise HTTPException(400, "مؤشر المزامنة غير صالح.")
    return sync_engine.pull(
        db,
        company_id=company_id,
        cursor=cursor_value,
        limit=limit,
        role=membership.role,
        include_reports=include_reports,
    )


# ---------------------------------------------------------------- products
# البند 18: الباركود — حروف إنجليزية وأرقام وشرطة، من 4 لـ 50.
# نفس الرمز ما يتكررش داخل نفس الشركة (بين الأصناف غير المحذوفة).
_BARCODE_RE = re.compile(r"^[A-Za-z0-9\-]{4,50}$")


def _clean_barcode(value: Optional[str]) -> Optional[str]:
    """ينضّف الباركود ويرفض غير الصالح برسالة عربية. الفاضي = بدون باركود."""
    if value is None:
        return None
    code = value.strip()
    if not code:
        return None
    if not _BARCODE_RE.match(code):
        raise HTTPException(
            400,
            "الباركود لازم يكون من 4 لـ 50 حرف/رقم — حروف إنجليزية وأرقام "
            "وشرطة (-) فقط.",
        )
    return code


def _ensure_barcode_free(db: Session, company_id: int, barcode: Optional[str],
                         exclude_id: Optional[int] = None) -> None:
    """يرفض باركود مكرر داخل الشركة، ويقول اسم الصنف اللي خده."""
    if not barcode:
        return
    query = db.query(Product).filter(
        Product.company_id == company_id,
        Product.deleted_at.is_(None),
        Product.barcode == barcode,
    )
    if exclude_id is not None:
        query = query.filter(Product.id != exclude_id)
    other = query.first()
    if other is not None:
        raise HTTPException(
            409, f"الباركود «{barcode}» مستخدم بالفعل في الصنف «{other.name}».")


def _product_json(db: Session, p: Product) -> dict:
    has_description = product_description_available(db.get_bind())
    return {
        "id": p.id, "name": p.name, "sku": p.sku, "barcode": p.barcode,
        "unit": p.unit,
        **(({"description": p.description}) if has_description else {}),
        "purchase_price": str(p.purchase_price),
        "selling_price": str(p.selling_price),
        "current_stock": str(p.current_stock),
        "minimum_stock": str(p.minimum_stock),
    }


@scoped.get("/products")
def list_products(company_id: int, q: Optional[str] = None,
                  low_stock: bool = False, limit: int = 50, offset: int = 0,
                  db: Session = Depends(get_db)):
    """الأصناف، مع بحث اختياري (اسم/كود/باركود) وفلتر «تحت حد الطلب»."""
    has_description = product_description_available(db.get_bind())
    query = db.query(Product).filter(Product.company_id == company_id,
                                      Product.deleted_at.is_(None))
    if has_description:
        # العمود deferred: بنطلبه هنا صريحًا عشان ييجي مع نفس الاستعلام
        # بدل استعلام إضافي لكل صنف (N+1).
        query = query.options(undefer(Product.description))
    products = query.all()
    needle = (q or "").strip().lower()
    if needle:
        products = [
            p for p in products
            if any(needle in value for value in (
                (p.name or "").lower(), (p.sku or "").lower(),
                (p.barcode or "").lower()))
        ]
    if low_stock:
        products = [p for p in products
                    if (p.minimum_stock or 0) > 0
                    and (p.current_stock or 0) <= (p.minimum_stock or 0)]
    # بند 22-2: ترقيم (افتراضي 50).
    start = max(0, offset)
    end = start + min(max(1, limit), 200)
    page = products[start:end]
    return [_product_json(db, p) for p in page]


@scoped.get("/products/by-barcode/{barcode}")
def get_product_by_barcode(company_id: int, barcode: str,
                           db: Session = Depends(get_db)):
    """صنف واحد بباركوده — لاختيار بند البيع/الشراء بالباركود."""
    code = _clean_barcode(barcode)
    product = None
    if code:
        product = (db.query(Product)
                   .filter(Product.company_id == company_id,
                           Product.deleted_at.is_(None),
                           Product.barcode == code)
                   .first())
    if product is None:
        raise HTTPException(404, "لا يوجد صنف بالباركود ده.")
    if product_description_available(db.get_bind()):
        product = (db.query(Product)
                   .options(undefer(Product.description))
                   .filter(Product.id == product.id).one())
    return _product_json(db, product)


@scoped.patch("/products/{product_id}")
def update_product(
    company_id: int, product_id: int,
    name: Optional[str] = None, sku: Optional[str] = None,
    barcode: Optional[str] = None, unit: Optional[str] = None,
    description: Optional[str] = None,
    purchase_price: Optional[Decimal] = None,
    selling_price: Optional[Decimal] = None,
    minimum_stock: Optional[Decimal] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """تعديل صنف: الاسم، الكود، الباركود، الوحدة/الوصف، الأسعار، حد الطلب.

    أي حقل مش مبعوت يفضل زي ما هو. لمسح الباركود ابعت `barcode=""`.
    """
    product = (db.query(Product)
               .filter(Product.company_id == company_id,
                       Product.id == product_id,
                       Product.deleted_at.is_(None))
               .one_or_none())
    if product is None:
        raise HTTPException(404, "الصنف غير موجود.")
    if purchase_price is not None and purchase_price < 0:
        raise HTTPException(400, "سعر الشراء لا يمكن أن يكون سالبًا.")
    if selling_price is not None and selling_price < 0:
        raise HTTPException(400, "سعر البيع لا يمكن أن يكون سالبًا.")
    if minimum_stock is not None and minimum_stock < 0:
        raise HTTPException(400, "حد الطلب لا يمكن أن يكون سالبًا.")

    if name is not None:
        clean_name = name.strip()
        if not clean_name:
            raise HTTPException(400, "اسم الصنف مطلوب.")
        duplicate = (db.query(Product)
                     .filter(Product.company_id == company_id,
                             Product.deleted_at.is_(None),
                             Product.id != product_id,
                             Product.name == clean_name)
                     .first())
        if duplicate is not None:
            raise HTTPException(409, f"يوجد صنف تاني بنفس الاسم «{clean_name}».")
        product.name = clean_name
    if barcode is not None:
        code = _clean_barcode(barcode)
        _ensure_barcode_free(db, company_id, code, exclude_id=product_id)
        product.barcode = code
    if sku is not None:
        product.sku = sku.strip() or None
    if unit is not None and unit.strip():
        product.unit = unit.strip()
    if purchase_price is not None:
        product.purchase_price = purchase_price
    if selling_price is not None:
        product.selling_price = selling_price
    if minimum_stock is not None:
        product.minimum_stock = minimum_stock
    if description is not None and product_description_available(db.get_bind()):
        product.description = description.strip() or None
    db.commit()
    db.refresh(product)
    return _product_json(db, product)


@scoped.post("/products")
def create_product(
    company_id: int, name: str, sku: Optional[str] = None,
    barcode: Optional[str] = None, unit: str = "قطعة",
    description: Optional[str] = None,
    purchase_price: Decimal = Decimal("0"), selling_price: Decimal = Decimal("0"),
    opening_stock_qty: Decimal = Decimal("0"),
    minimum_stock: Decimal = Decimal("0"),
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """
    Create a product. If it starts with stock already on hand, the stock is
    received at `purchase_price` and its value is posted as
    Inventory Dr / Owner Capital Cr (owner contribution, spec §71 assumption)
    — one DB transaction for product + movement + journal entry.
    In catalog_mode, opening_stock_qty is ignored (definition-only catalog).
    """
    if not name.strip():
        raise HTTPException(400, "اسم المنتج مطلوب.")
    if purchase_price < 0 or selling_price < 0 or opening_stock_qty < 0:
        raise HTTPException(400, "الأسعار والكميات لا يمكن أن تكون سالبة.")
    # البند 18: باركود منضّف وفريد داخل الشركة قبل أي حفظ.
    barcode = _clean_barcode(barcode)
    _ensure_barcode_free(db, company_id, barcode)

    # توحيد الاسم: منع تكرار صنف بنفس الاسم (بعد التوحيد) — نُعيد الصنف
    # الموجود بدل إنشاء صنف جديد (البند A2).
    def _norm_name(s: str) -> str:
        import re as _re
        v = s.strip().replace('\u0640', '')
        v = _re.sub(r'\s+', ' ', v)
        for ch in 'أإآٱ':
            v = v.replace(ch, 'ا')
        v = v.replace('ى', 'ي').replace('ة', 'ه')
        return v.lower()

    norm = _norm_name(name)
    existing = (
        db.query(Product)
        .filter(Product.company_id == company_id, Product.deleted_at.is_(None))
        .all()
    )
    for p in existing:
        if _norm_name(p.name) == norm:
            # صنف موجود بنفس الاسم (بعد التوحيد) — نُعيدّه بدل إنشاء تكرار.
            return {"id": p.id, "name": p.name}

    company = db.query(Company).filter(Company.id == company_id).one()
    # create_product_row يتعامل مع عمود description الغائب (UndefinedColumn
    # كان بيرجع 500 عند حفظ صنف جديد) — شوف الدالة في models/inventory.py.
    product = create_product_row(
        db, company_id=company_id, name=name.strip(), sku=sku,
        barcode=barcode, unit=unit, description=description,
        purchase_price=purchase_price, selling_price=selling_price,
        minimum_stock=minimum_stock,
    )

    # catalog_mode: تعريف فقط — لا مخزون افتتاحي ولا قيد مساهمة رأس مال.
    if opening_stock_qty > 0 and not company.catalog_mode:
        if purchase_price <= 0:
            raise HTTPException(400, "لا يمكن إضافة رصيد افتتاحي بدون تكلفة شراء صحيحة.")
        opening_stock_value(
            db, company_id=company_id, entry_date=date.today(), product=product,
            quantity=opening_stock_qty, unit_cost=purchase_price,
        )
        AccountingService.create_opening_stock(
            db, company_id=company_id, entry_date=date.today(),
            amount=opening_stock_qty * purchase_price,
            description=f"بضاعة افتتاحية - {product.name}",
        )
    db.commit()
    return {"id": product.id, "name": product.name}


def _stock_is_off(db: Session, company_id: int) -> bool:
    """هل المخزون متوقف؟ (البند 20-5/20-6) — وضع الأصناف أو المفتاح مقفول."""
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    if company is None:
        return False
    # المصدر الوحيد للحالة: وضع الأصناف. الإيقاف من الإعدادات بيضبطه، وده
    # اللي بيمنع أي شركة قديمة (الحقل inventory_enabled=false افتراضيًا)
    # إنها تتقفل بالغلط.
    return bool(company.catalog_mode)


def _ensure_stock_on(db: Session, company_id: int) -> None:
    """كميات المخزون وتقاريره ما تظهرش لما المفتاح مقفول — رفض واضح."""
    if _stock_is_off(db, company_id):
        raise HTTPException(
            400,
            "المخزون متوقف من إعدادات الشركة — الكميات وتقارير المخزون مش متاحة. "
            "فعّل المخزون الأول؛ القيود والأرصدة القديمة زي ما هي.",
        )


@scoped.get("/stock/reconciliation")
def stock_reconciliation(company_id: int, db: Session = Depends(get_db)):
    """مطابقة رصيد المخزون في الأستاذ مع قيمة الأصناف في النظام (البند 18-C)."""
    _ensure_stock_on(db, company_id)
    return stocktake_service.reconciliation(db, company_id)


@scoped.get("/reports/stock-movements")
def report_stock_movements(company_id: int, limit: int = 200,
                           db: Session = Depends(get_db)):
    """حركات المخزون: شراء/بيع/تسوية — باسم الصنف وتكلفتها."""
    _ensure_stock_on(db, company_id)
    limit = max(1, min(limit, 500))
    return {"rows": stocktake_service.movements(db, company_id, limit)}


def _parse_stocktake_items(raw: str) -> list[dict]:
    """بنود الجرد من الواجهة: [{"product_id", "counted_qty"}] — أرقام كنصوص."""
    try:
        rows = json.loads(raw)
    except (TypeError, ValueError):
        raise HTTPException(400, "صيغة بنود الجرد غير صحيحة.")
    if not isinstance(rows, list) or not rows:
        raise HTTPException(400, "الجرد لازم يحتوي صنفًا واحدًا على الأقل.")
    parsed = []
    for row in rows:
        if not isinstance(row, dict):
            raise HTTPException(400, "صيغة بنود الجرد غير صحيحة.")
        parsed.append({
            "product_id": row.get("product_id"),
            "counted_qty": row.get("counted_qty"),
        })
    return parsed


@scoped.post("/stocktake")
def post_stocktake(company_id: int, items_json: str,
                   entry_date: Optional[date] = None,
                   record: CompanyUser = Depends(RoleChecker("record")),
                   db: Session = Depends(get_db)):
    """تطبيق جرد: الرصيد يصير الكمية المعدودة، والفرق يرحّل على فروق الجرد."""
    _ensure_stock_on(db, company_id)
    try:
        counts = _parse_stocktake_items(items_json)
        from app.accounting.tax_returns import ensure_not_locked
        entry = entry_date or date.today()
        ensure_not_locked(db, company_id, entry.strftime("%Y-%m"))
        result = stocktake_service.apply_stocktake(
            db, company_id=company_id, entry_date=entry, counts=counts,
        )
        db.commit()
        return result
    except Exception as e:
        db.rollback()
        _friendly_error(e, db)


@scoped.get("/dashboard")
def dashboard(company_id: int, start: Optional[date] = None, db: Session = Depends(get_db)):
    """Dashboard cards for the period starting at `start` (default: this month)."""
    today = date.today()
    month_start = start or today.replace(day=1)
    from app.cache import get as cache_get, set as cache_set
    _ck = ("dashboard", str(month_start))
    _cached = cache_get(company_id, _ck)
    if _cached is not None:
        return _cached
    cash = party_ledger_balance(db, company_id, SystemAccountCode.CASH.value)
    bank = party_ledger_balance(db, company_id, SystemAccountCode.BANK.value)
    receivable = party_ledger_balance(db, company_id, SystemAccountCode.ACCOUNTS_RECEIVABLE.value)
    payable = party_ledger_balance(db, company_id, SystemAccountCode.ACCOUNTS_PAYABLE.value)
    pl_period = profit_and_loss(db, company_id, start=month_start, end=today)
    # البند 20-6 (تعديل): البرنامج حسابات فقط — مفيش نظام تكاليف يفصل
    # المشتريات اللي اتباعت من اللي لسه في المخزون، فتكلفة المبيعات =
    # مشتريات الفترة (اللي في المخزون + اللي اتخصم منها)، وصافي الربح =
    # المبيعات − المشتريات − المصروفات.
    purchases = period_purchases(db, company_id, month_start)
    net_profit = pl_period["revenue"] - purchases - pl_period["operating_expenses"]
    _result = {
        "رصيد_الخزينة": str(cash), "رصيد_البنك": str(bank),
        "لدى_العملاء": str(receivable), "للموردين": str(payable),
        "مبيعات_الفترة": str(pl_period["revenue"]), "المشتريات": str(purchases),
        "تكلفة_المبيعات": str(purchases),
        "مشتريات_المخزون": str(
            Decimal("0.00") if _stock_is_off(db, company_id)
            else inventory_purchases(db, company_id, month_start)),
        "أصناف_بدون_تكلفة": zero_cost_sold_products(
            db, company_id, month_start, today),
        "المصروفات": str(pl_period["operating_expenses"]), "صافي_الربح": str(net_profit),
        "العملة": "ج.م",
        "مبيعات_آخر_6أشهر": monthly_sales_series(db, company_id, months=6),
        "أفضل_الأصناف": top_selling_products(db, company_id, month_start, today),
        # المخزون متوقف → مفيش تنبيه كميات ولا أصناف تحت الحد.
        "أصناف_تحت_الحد": (
            {"count": 0, "items": []}
            if _stock_is_off(db, company_id)
            else low_stock_products(db, company_id)
        ),
        "الضريبة_المستحقة": str(_vat_due(db, company_id)),
        "آخر_العمليات": _recent_entries(db, company_id),
    }
    cache_set(company_id, _ck, _result, ttl=45)
    return _result


def _vat_due(db: Session, company_id: int) -> Decimal:
    """صافي ض.ق.م المستحق: مخرجات ناقص مدخلات، من الشجرة القديمة والجديدة.

    الشركات التي بدأت على الشجرة القديمة (4 أرقام) قيودها هناك، والجديدة
    (6 أرقام) في حسابات الأدوار — نجمع الاثنين كي لا يظهر الرقم صفرًا بعد
    الترحيل التدريجي.
    """
    total = (
        party_ledger_balance(db, company_id, SystemAccountCode.OUTPUT_VAT_PAYABLE.value)
        - party_ledger_balance(db, company_id, SystemAccountCode.INPUT_VAT_RECEIVABLE.value)
    )
    try:
        from app.accounting.erp_reports import vat_summary
        total += vat_summary(db, company_id)["net_vat_due"]
    except Exception:
        # شركة لم تُزرع لها شجرة الأدوار بعد — الرقم القديم يكفي.
        logger.debug("erp vat summary unavailable", exc_info=True)
    return total


_RECENT_KIND_LABELS = {
    "sale": "بيع", "purchase": "شراء", "customer_payment": "قبض",
    "supplier_payment": "دفع", "expense": "مصروف", "capital": "رأس مال",
    "owner_withdrawal": "سحب شخصي", "transfer": "تحويل",
    "depreciation": "إهلاك", "opening_balance": "أرصدة افتتاحية",
    "fixed_asset": "أصل ثابت",
    "vat_settlement": "تسوية ض.ق.م",
}


def _recent_entries(db: Session, company_id: int, limit: int = 5) -> list[dict]:
    """آخر القيود اليومية للعرض في الرئيسية — التاريخ والبيان والمبلغ والنوع."""
    entries = (
        db.query(JournalEntry)
        .filter(JournalEntry.company_id == company_id)
        .order_by(JournalEntry.entry_date.desc(), JournalEntry.id.desc())
        .limit(limit).all()
    )
    return [{
        "id": e.id, "date": e.entry_date.isoformat(),
        "description": e.description,
        "amount": str(sum((line.debit for line in e.lines), Decimal("0.00"))),
        "kind": e.reference_type,
        "kind_label": _RECENT_KIND_LABELS.get(e.reference_type, "قيد"),
        "status": "مرحّل",
    } for e in entries]


# ---------------------------------------------------------------- chart of accounts
@scoped.get("/accounts")
def list_accounts(company_id: int, db: Session = Depends(get_db)):
    """شجرة الحسابات كاملة بالترتيب الشجري وبيانات الأدوار والترحيل.

    الواجهة تعرضها كشجرة (level) وتُظهر: رئيسي / يقبل الترحيل / من دفتر
    العملاء — والأرصدة من نفس مصدر التقارير (account_totals).
    """
    from app.models.accounts import AccountType
    from app.accounting.erp_reports import account_totals

    accounts = (
        db.query(Account)
        .filter(Account.company_id == company_id)
        .order_by(Account.code).all()
    )
    balances = {r["account_id"]: r["balance"] for r in account_totals(db, company_id)}
    codes = {a.id: a.code for a in accounts}
    types = {t.id: t.code for t in db.query(AccountType).all()}
    return [{
        "id": a.id, "code": a.code, "name_ar": a.name_ar, "name_en": a.name_en,
        "parent_code": codes.get(a.parent_id), "level": a.level or 1,
        "normal_balance": a.normal_balance, "is_contra": bool(a.is_contra),
        "statement": a.statement, "is_postable": bool(a.is_postable),
        "subledger": a.subledger or "NONE",
        "allow_manual_posting": bool(a.allow_manual_posting),
        "system_role": a.system_role, "tax_deductible": a.tax_deductible,
        "account_type": types.get(a.account_type_id),
        "balance": str(balances.get(a.id, Decimal("0.00"))),
    } for a in accounts]


# ---------------------------------------------------------------- opening balances
def _live_opening_entry_list(db: Session, company_id: int) -> list[JournalEntry]:
    """قيود الأرصدة الافتتاحية السارية: اللي لسه ما اتعملهاش قيد عكس (البند 20-2).

    بعد التصحيح بيفضل القيد القديم في الدفاتر (ممنوع الحذف) لكنه ملغى بقيد
    عكس، فبيخرج من القائمة دي.
    """
    entries = db.query(JournalEntry).filter(
        JournalEntry.company_id == company_id,
        JournalEntry.reference_type == "opening_balance",
    ).order_by(JournalEntry.id.asc()).all()
    reversed_ids = {
        e.is_reversal_of
        for e in db.query(JournalEntry).filter(
            JournalEntry.company_id == company_id,
            JournalEntry.is_reversal_of.isnot(None),
        ).all()
    }
    return [e for e in entries if e.id not in reversed_ids]


def _opening_balance_entry(db: Session, company_id: int) -> Optional[JournalEntry]:
    live = _live_opening_entry_list(db, company_id)
    return live[-1] if live else None


def _opening_balances_of(entry: Optional[JournalEntry]) -> dict:
    """أرصدة النموذج كما تُقرأ من القيد: كل مبلغ = مدين − دائن لحساب الدور."""
    amounts: dict[str, Decimal] = {}
    fixed_account: Optional[str] = None
    if entry is not None:
        for line in entry.lines:
            role = (line.account.system_role or "").strip()
            if not role:
                continue
            amounts[role] = amounts.get(role, Decimal("0.00")) + line.debit - line.credit
            if role.startswith("FA_") and fixed_account is None:
                fixed_account = line.account.code
    fixed_assets = sum(
        (v for k, v in amounts.items() if k.startswith("FA_")), Decimal("0.00")
    )
    return {
        "cash": str(amounts.get("CASH", Decimal("0.00"))),
        "bank": str(amounts.get("BANK", Decimal("0.00"))),
        "customers": str(amounts.get("AR_CONTROL", Decimal("0.00"))),
        "inventory": str(amounts.get("INVENTORY", Decimal("0.00"))),
        "fixed_assets": str(fixed_assets),
        "fixed_assets_account": fixed_account,
        "suppliers": str(-amounts.get("AP_CONTROL", Decimal("0.00"))),
        "capital": str(-amounts.get("OWNER_CAPITAL", Decimal("0.00"))),
        "retained_difference": str(amounts.get("RETAINED_EARNINGS", Decimal("0.00"))),
    }


@scoped.get("/opening-balances")
def get_opening_balances(company_id: int, db: Session = Depends(get_db)):
    """حالة الأرصدة الافتتاحية — الواجهة تعرض «مسجلة» وتعطّل النموذج.

    القيد واحد لكل شركة؛ القراءة هنا تجعل إعادة المحاولة آمنة (idempotent):
    العميل يعرف قبل الإرسال إن القيد موجود بالفعل.
    """
    entry = _opening_balance_entry(db, company_id)
    if entry is None:
        return {"posted": False, "journal_entry_id": None, "entry_date": None,
                "total": "0.00", "lines": [],
                "balances": _opening_balances_of(None)}
    debit = sum((l.debit for l in entry.lines), Decimal("0.00"))
    return {
        "posted": True,
        "journal_entry_id": entry.id,
        "entry_date": entry.entry_date.isoformat(),
        "total": str(debit),
        "balances": _opening_balances_of(entry),
        "lines": [{
            "account": f"{l.account.code} — {l.account.name_ar}",
            "role": l.account.system_role,
            "debit": str(l.debit), "credit": str(l.credit),
        } for l in entry.lines],
    }


@scoped.post("/opening-balances")
def post_opening_balances(
    company_id: int,
    cash: Decimal = Decimal("0"), bank: Decimal = Decimal("0"),
    customers: Decimal = Decimal("0"), inventory: Decimal = Decimal("0"),
    fixed_assets: Decimal = Decimal("0"), suppliers: Decimal = Decimal("0"),
    capital: Optional[Decimal] = None,
    fixed_assets_account: Optional[str] = None,
    entry_date: Optional[date] = None,
    capital_auto: bool = False,
    post_difference_to_retained: bool = False,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """قيْد واحد للأرصدة الافتتاحية عند بداية العمل على البرنامج.

    لا يُعاد ترحيل قيود قديمة ولا تُفتح الأرصدة مرتين: القيد يُرفض لو كان
    مسجلًا بالفعل (التعديل لاحقًا يكون بقيد عكس، لا بحذف).

    رأس المال التلقائي: `capital_auto=true` يحسب حقوق الملكية = الأصول −
    الخصوم، ويُرحّل الفرق السالب على الأرباح المرحّلة (خسائر). وبدون التلقائي
    يُمرَّر `capital`؛ وأي فرق متبقٍّ يُرحَّل على الأرباح المرحّلة لو طلب
    العميل ذلك (`post_difference_to_retained`)، وإلا يُرفض القيد.
    """
    from app.accounting.erp_posting import ErpLine, ErpPostingError, opening_balance
    from app.accounting.periods import PeriodLockedError, ensure_period_open

    if _live_opening_entry_list(db, company_id):
        raise HTTPException(
            400,
            "الأرصدة الافتتاحية مسجلة بالفعل. أي تعديل بعد الترحيل يكون بقيد عكس "
            "من «تصحيح الأرصدة الافتتاحية».",
        )

    entry_date = entry_date or date.today()
    try:
        ensure_period_open(db, company_id, entry_date)
    except PeriodLockedError as e:
        raise HTTPException(400, str(e))

    lines, debit_total = _opening_lines(
        db, company_id, cash=cash, bank=bank, customers=customers,
        inventory=inventory, fixed_assets=fixed_assets,
        fixed_assets_account=fixed_assets_account, suppliers=suppliers,
        capital=capital, capital_auto=capital_auto,
        post_difference_to_retained=post_difference_to_retained,
    )

    try:
        entry = opening_balance(db, company_id=company_id, entry_date=entry_date, lines=lines)
    except ErpPostingError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    db.commit()
    return {
        "journal_entry_id": entry.id, "status": "ok", "total": str(debit_total),
        "owner_capital": str(sum((l.credit for l in lines if l.role == "OWNER_CAPITAL"),
                                  Decimal("0.00"))),
        "retained_difference": str(
            sum((l.credit - l.debit for l in lines if l.role == "RETAINED_EARNINGS"),
                Decimal("0.00"))),
    }


@scoped.post("/opening-balances/correct")
def correct_opening_balances(
    company_id: int,
    reason: str = "",
    cash: Decimal = Decimal("0"), bank: Decimal = Decimal("0"),
    customers: Decimal = Decimal("0"), inventory: Decimal = Decimal("0"),
    fixed_assets: Decimal = Decimal("0"), suppliers: Decimal = Decimal("0"),
    capital: Optional[Decimal] = None,
    fixed_assets_account: Optional[str] = None,
    entry_date: Optional[date] = None,
    capital_auto: bool = False,
    post_difference_to_retained: bool = False,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """تصحيح الأرصدة الافتتاحية (البند 20-2): عكس القيد القديم + قيد جديد.

    القيد المرحّل لا يُعدَّل ولا يُحذف: الاتنين بيتسجلوا في معاملة واحدة،
    والسبب بيتسجل في سجل التدقيق. الفترة المقفولة بترفض العملية كلها.
    """
    from app.accounting.engine import AccountingService
    from app.accounting.erp_posting import ErpPostingError, opening_balance
    from app.accounting.periods import PeriodLockedError, ensure_period_open

    live = _live_opening_entry_list(db, company_id)
    if not live:
        raise HTTPException(404, "مفيش أرصدة افتتاحية مسجلة تتصحح.")
    reason = (reason or "").strip()
    if not reason:
        raise HTTPException(400, "سبب التصحيح مطلوب في سجل التدقيق.")

    entry_date = entry_date or date.today()
    try:
        ensure_period_open(db, company_id, entry_date)
    except PeriodLockedError as e:
        raise HTTPException(400, str(e))

    # كل التحقق بيحصل قبل أي كتابة، فالمعاملة إما تكمل كلها أو تتلغي كلها.
    lines, debit_total = _opening_lines(
        db, company_id, cash=cash, bank=bank, customers=customers,
        inventory=inventory, fixed_assets=fixed_assets,
        fixed_assets_account=fixed_assets_account, suppliers=suppliers,
        capital=capital, capital_auto=capital_auto,
        post_difference_to_retained=post_difference_to_retained,
    )

    try:
        for old in live:
            AccountingService.reverse_journal_entry(
                db, company_id=company_id, original_entry=old,
                entry_date=entry_date,
                description=f"عكس أرصدة افتتاحية — {reason}",
            )
        entry = opening_balance(
            db, company_id=company_id, entry_date=entry_date, lines=lines,
            description=f"أرصدة افتتاحية (مصححة) — {reason}",
        )
        db.add(AuditLog(
            company_id=company_id, user_id=getattr(record, "user_id", None),
            action="correct_opening_balance", entity_type="journal_entry",
            entity_id=entry.id,
            old_value=",".join(str(o.id) for o in live),
            new_value=f"{reason}|{debit_total}",
        ))
        db.commit()
    except ErpPostingError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception:
        db.rollback()
        raise

    return {
        "journal_entry_id": entry.id, "status": "ok", "total": str(debit_total),
        "reversed_entry_ids": [o.id for o in live],
        "owner_capital": str(sum((l.credit for l in lines if l.role == "OWNER_CAPITAL"),
                                  Decimal("0.00"))),
        "retained_difference": str(
            sum((l.credit - l.debit for l in lines if l.role == "RETAINED_EARNINGS"),
                Decimal("0.00"))),
    }


def _opening_lines(
    db: Session, company_id: int, *,
    cash: Decimal = Decimal("0"), bank: Decimal = Decimal("0"),
    customers: Decimal = Decimal("0"), inventory: Decimal = Decimal("0"),
    fixed_assets: Decimal = Decimal("0"), suppliers: Decimal = Decimal("0"),
    capital: Optional[Decimal] = None,
    fixed_assets_account: Optional[str] = None,
    capital_auto: bool = False,
    post_difference_to_retained: bool = False,
) -> tuple[list, Decimal]:
    """سطور القيد الافتتاحي بعد التحقق — مستخدمة في التسجيل وفي التصحيح (20-2)."""
    from app.accounting.erp_posting import ErpLine

    def amount(value: Decimal, label: str) -> Decimal:
        if value < 0:
            raise HTTPException(400, f"{label}: الأرصدة الافتتاحية لا تكون سالبة.")
        return value.quantize(Decimal("0.01"))

    cash = amount(cash, "الخزينة")
    bank = amount(bank, "البنك")
    customers = amount(customers, "العملاء")
    inventory = amount(inventory, "المخزون")
    fixed_assets = amount(fixed_assets, "الأصول الثابتة")
    suppliers = amount(suppliers, "الموردون")
    capital_value = None if capital is None else amount(capital, "رأس المال")
    fixed_assets_account = (fixed_assets_account or "").strip()

    lines: list[ErpLine] = []
    if cash: lines.append(ErpLine(role="CASH", debit=cash))
    if bank: lines.append(ErpLine(role="BANK", debit=bank))
    if customers: lines.append(ErpLine(role="AR_CONTROL", debit=customers))
    if inventory: lines.append(ErpLine(role="INVENTORY", debit=inventory))
    if fixed_assets:
        if not fixed_assets_account:
            raise HTTPException(400, "اختر حساب الأصول الثابتة (صافي) قبل الحفظ.")
        fa_account = (
            db.query(Account)
            .filter(
                Account.company_id == company_id,
                Account.code == fixed_assets_account,
            )
            .one_or_none()
        )
        if (
            fa_account is None
            or not fa_account.is_postable
            or not (fa_account.system_role or "").startswith("FA_")
        ):
            raise HTTPException(
                400,
                "حساب الأصول الثابتة لازم يكون حساب أصل من شجرة الحسابات.",
            )
        lines.append(ErpLine(code=fixed_assets_account, debit=fixed_assets))
    if suppliers: lines.append(ErpLine(role="AP_CONTROL", credit=suppliers))

    debit_total = sum((l.debit for l in lines), Decimal("0.00"))
    credit_total = sum((l.credit for l in lines), Decimal("0.00"))
    net_assets = debit_total - credit_total      # صافي الأصول = حقوق الملكية

    if capital_auto:
        # رأس المال التلقائي: صافي الأصول للمالك، والخسارة الصافية على المرحّلة.
        if net_assets > 0:
            lines.append(ErpLine(role="OWNER_CAPITAL", credit=net_assets))
        elif net_assets < 0:
            lines.append(ErpLine(role="RETAINED_EARNINGS", debit=-net_assets))
    else:
        if capital_value:
            lines.append(ErpLine(role="OWNER_CAPITAL", credit=capital_value))
        difference = net_assets - (capital_value or Decimal("0.00"))
        if difference != 0:
            if not post_difference_to_retained:
                raise HTTPException(
                    400,
                    f"الأرصدة غير متوازنة: الفرق {difference} ج.م. "
                    "عدّل رأس المال أو الأرصدة حتى يصبح الفرق صفرًا.",
                )
            # فرق الأرباح المرحّلة: يظهر كسطر مستقل بدل ما يتخبى في رأس المال.
            if difference > 0:
                lines.append(ErpLine(role="RETAINED_EARNINGS", credit=difference))
            else:
                lines.append(ErpLine(role="RETAINED_EARNINGS", debit=-difference))

    debit_total = sum((l.debit for l in lines), Decimal("0.00"))
    credit_total = sum((l.credit for l in lines), Decimal("0.00"))
    if debit_total != credit_total:
        raise HTTPException(
            400,
            f"الأرصدة غير متوازنة: الفرق {debit_total - credit_total} ج.م.",
        )
    if debit_total == 0:
        raise HTTPException(400, "أدخل رصيدًا واحدًا على الأقل.")
    return lines, debit_total


# ---------------------------------------------------------------- fixed assets
@scoped.get("/fixed-assets")
def list_fixed_assets(company_id: int, db: Session = Depends(get_db)):
    """سجل الأصول الثابتة: الفئة والتكلفة ومجمع الإهلاك والقيمة الدفترية."""
    from app.accounting.fixed_assets import asset_row
    rows = (
        db.query(FixedAsset)
        .filter(FixedAsset.company_id == company_id)
        .order_by(FixedAsset.acquisition_date, FixedAsset.id).all()
    )
    return [asset_row(a) for a in rows]


@scoped.post("/fixed-assets")
def add_fixed_asset(
    company_id: int,
    name: str,
    cost: Decimal,
    acquisition_date: Optional[date] = None,
    category: str = "FA_MACHINERY",
    source: str = "cash",
    useful_life_years: Optional[int] = None,
    salvage_value: Decimal = Decimal("0"),
    notes: Optional[str] = None,
    is_opening: bool = False,
    supplier_id: Optional[int] = None,
    paid_now: Decimal = Decimal("0"),
    payment_source: str = "cash",
    vat_rate: Decimal = Decimal("0"),
    price_includes_vat: bool = False,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """إضافة أصل: من الخزينة/البنك/مورد آجل بقيد شراء، أو أصل افتتاحي بدون قيد.

    البند 20-3: مورد آجل + مدفوع الآن اختياري، وضريبة المدخلات لو الشركة مسجلة.
    """
    from app.accounting.fixed_assets import (
        FixedAssetError, asset_row, create_asset,
    )
    from app.accounting.periods import PeriodLockedError

    try:
        asset = create_asset(
            db, company_id=company_id, name=name, cost=cost,
            acquisition_date=acquisition_date or date.today(),
            category=category, source=source,
            useful_life_years=useful_life_years, salvage_value=salvage_value,
            notes=notes, is_opening=is_opening,
            supplier_id=supplier_id, paid_now=paid_now,
            payment_source=payment_source, vat_rate=vat_rate,
            price_includes_vat=price_includes_vat,
        )
        db.commit()
    except (FixedAssetError, PeriodLockedError) as e:
        db.rollback()
        raise HTTPException(400, str(e))
    return asset_row(asset)


@scoped.post("/fixed-assets/{asset_id}/depreciate")
def depreciate_fixed_asset(
    company_id: int, asset_id: int, months: int = 1,
    entry_date: Optional[date] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """ترحيل إهلاك شهر أو أكثر (بحد أقصى القيمة المتبقية القابلة للإهلاك)."""
    from app.accounting.fixed_assets import (
        FixedAssetError, asset_row, depreciate_asset,
    )
    from app.accounting.periods import PeriodLockedError

    asset = (
        db.query(FixedAsset)
        .filter(FixedAsset.company_id == company_id, FixedAsset.id == asset_id)
        .one_or_none()
    )
    if asset is None:
        raise HTTPException(404, "الأصل غير موجود في هذه الشركة.")
    try:
        entry, amount = depreciate_asset(
            db, company_id=company_id, asset=asset, months=months,
            entry_date=entry_date,
        )
        db.commit()
    except (FixedAssetError, PeriodLockedError) as e:
        db.rollback()
        raise HTTPException(400, str(e))
    return {"journal_entry_id": entry.id, "amount": str(amount),
            "asset": asset_row(asset)}


# ---------------------------------------------------------------- customers
@scoped.post("/customers")
def create_customer(
    company_id: int, name: str, phone: Optional[str] = None,
    address: Optional[str] = None, country: Optional[str] = None,
    tax_id: Optional[str] = None, notes: Optional[str] = None,
    opening_balance: Decimal = Decimal("0"),
    tax_reg_no: Optional[str] = None, tax_file_no: Optional[str] = None,
    national_id_or_passport: Optional[str] = None,
    party_type: str = "company", withholding_deducted: bool = False,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    # بيانات الإقرارات الضريبية (9 أرقام عند وجودها) — تُتحقق هنا لا في الواجهة.
    if tax_reg_no and not (len(tax_reg_no.strip()) == 9 and tax_reg_no.strip().isdigit()):
        raise HTTPException(400, "الرقم الضريبي لازم يكون 9 أرقام.")
    customer = Customer(
        company_id=company_id, name=name, phone=phone,
        address=(address or None), country=(country or None),
        tax_id=(tax_id or None), notes=(notes or None),
        opening_balance=opening_balance,
        tax_reg_no=(tax_reg_no or None), tax_file_no=(tax_file_no or None),
        national_id_or_passport=(national_id_or_passport or None),
        party_type=party_type, withholding_deducted=withholding_deducted)
    db.add(customer)
    db.commit()
    return {"id": customer.id, "name": customer.name}


@scoped.get("/customers")
def list_customers(company_id: int, limit: int = 50, offset: int = 0,
                    db: Session = Depends(get_db)):
    customers = (db.query(Customer).filter(Customer.company_id == company_id)
                 .order_by(Customer.name)
                 .offset(max(0, offset)).limit(min(max(1, limit), 200)).all())
    return [{"id": c.id, "name": c.name, "phone": c.phone,
             "address": c.address, "country": c.country,
             "tax_id": c.tax_id, "notes": c.notes,
             "tax_reg_no": c.tax_reg_no, "tax_file_no": c.tax_file_no,
             "national_id_or_passport": c.national_id_or_passport,
             "party_type": c.party_type} for c in customers]


@scoped.get("/customers/balances")
def customer_balances(company_id: int, db: Session = Depends(get_db)):
    """Ledger balance per customer (AR lines linked to each customer) — what
    the customers screen shows against every name. Unpaid opening balances
    count too (the AR account itself starts from them)."""
    from app.models.journal import JournalEntryLine, JournalEntry
    from app.models.accounts import Account
    from app.models.parties import Customer as CustomerModel
    rows = (
        db.query(
            JournalEntryLine.customer_id,
            func.coalesce(func.sum(JournalEntryLine.debit) - func.sum(JournalEntryLine.credit), 0),
        )
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .join(Account, Account.id == JournalEntryLine.account_id)
        .filter(
            JournalEntry.company_id == company_id,
            JournalEntryLine.customer_id.isnot(None),
            Account.code == SystemAccountCode.ACCOUNTS_RECEIVABLE.value,
        )
        .group_by(JournalEntryLine.customer_id)
        .all()
    )
    balances = {cid: Decimal(str(net)) for cid, net in rows}
    for c in db.query(CustomerModel).filter(CustomerModel.company_id == company_id).all():
        balances.setdefault(c.id, Decimal("0"))
    return {str(cid): float(v) for cid, v in sorted(balances.items())}


@scoped.get("/suppliers/balances")
def supplier_balances(company_id: int, db: Session = Depends(get_db)):
    """Ledger balance per supplier (credit minus debit on AP lines) — positive
    means we still owe them."""
    from app.models.journal import JournalEntryLine, JournalEntry
    from app.models.accounts import Account
    from app.models.parties import Supplier as SupplierModel
    rows = (
        db.query(
            JournalEntryLine.supplier_id,
            func.coalesce(func.sum(JournalEntryLine.credit) - func.sum(JournalEntryLine.debit), 0),
        )
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .join(Account, Account.id == JournalEntryLine.account_id)
        .filter(
            JournalEntry.company_id == company_id,
            JournalEntryLine.supplier_id.isnot(None),
            Account.code == SystemAccountCode.ACCOUNTS_PAYABLE.value,
        )
        .group_by(JournalEntryLine.supplier_id)
        .all()
    )
    balances = {sid: Decimal(str(net)) for sid, net in rows}
    for s in db.query(SupplierModel).filter(SupplierModel.company_id == company_id).all():
        balances.setdefault(s.id, Decimal("0"))
    return {str(sid): float(v) for sid, v in sorted(balances.items())}


@scoped.get("/customers/{customer_id}/statement")
def get_customer_statement(company_id: int, customer_id: int, db: Session = Depends(get_db)):
    s = customer_statement(db, company_id, customer_id)
    return {
        "اسم_العميل": s["customer_name"], "الرصيد_الافتتاحي": str(s["opening_balance"]),
        "الرصيد_الختامي": str(s["closing_balance"]),
        "الحركات": [{"التاريخ": str(l.line_date), "البيان": l.description,
                      "مدين": str(l.debit), "دائن": str(l.credit), "الرصيد": str(l.running_balance)}
                     for l in s["lines"]],
    }


# ---------------------------------------------------------------- suppliers
@scoped.post("/suppliers")
def create_supplier(
    company_id: int, name: str, phone: Optional[str] = None,
    address: Optional[str] = None, country: Optional[str] = None,
    tax_id: Optional[str] = None, notes: Optional[str] = None,
    opening_balance: Decimal = Decimal("0"),
    tax_reg_no: Optional[str] = None, tax_file_no: Optional[str] = None,
    national_id_or_passport: Optional[str] = None,
    party_type: str = "company", withholding_deducted: bool = False,
    bank_details: Optional[str] = None, activity: Optional[str] = None,
    supplier_kind: str = "registered",
    applies_advance_payments: bool = False, has_form8: bool = False,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    if supplier_kind not in ("registered", "no_invoice"):
        raise HTTPException(400, "نوع المورد لازم يكون registered أو no_invoice.")
    if supplier_kind == "no_invoice":
        # مورد بدون فاتورة: بياناته الضريبية مالهاش معنى — ما تتخزنش.
        tax_reg_no = None
        tax_file_no = None
    if tax_reg_no and not (len(tax_reg_no.strip()) == 9 and tax_reg_no.strip().isdigit()):
        raise HTTPException(400, "الرقم الضريبي لازم يكون 9 أرقام.")
    supplier = Supplier(
        company_id=company_id, name=name, phone=phone,
        address=(address or None), country=(country or None),
        tax_id=(tax_id or None), notes=(notes or None),
        opening_balance=opening_balance,
        tax_reg_no=(tax_reg_no or None), tax_file_no=(tax_file_no or None),
        national_id_or_passport=(national_id_or_passport or None),
        party_type=party_type, withholding_deducted=withholding_deducted,
        bank_details=(bank_details or None), activity=(activity or None),
        supplier_kind=supplier_kind,
        applies_advance_payments=applies_advance_payments,
        has_form8=has_form8)
    db.add(supplier)
    db.commit()
    return {"id": supplier.id, "name": supplier.name, "supplier_kind": supplier.supplier_kind,
            "applies_advance_payments": bool(supplier.applies_advance_payments),
            "has_form8": bool(supplier.has_form8)}


@scoped.get("/suppliers")
def list_suppliers(company_id: int, limit: int = 50, offset: int = 0,
                    db: Session = Depends(get_db)):
    suppliers = (db.query(Supplier).filter(Supplier.company_id == company_id)
                 .order_by(Supplier.name)
                 .offset(max(0, offset)).limit(min(max(1, limit), 200)).all())
    return [{"id": s.id, "name": s.name, "phone": s.phone,
             "address": s.address, "country": s.country,
             "tax_id": s.tax_id, "notes": s.notes,
             "tax_reg_no": s.tax_reg_no, "tax_file_no": s.tax_file_no,
             "national_id_or_passport": s.national_id_or_passport,
             "party_type": s.party_type,
             "supplier_kind": s.supplier_kind or "registered",
             "applies_advance_payments": bool(s.applies_advance_payments),
             "has_form8": bool(s.has_form8)} for s in suppliers]


@scoped.get("/suppliers/{supplier_id}/statement")
def get_supplier_statement(company_id: int, supplier_id: int, db: Session = Depends(get_db)):
    s = supplier_statement(db, company_id, supplier_id)
    return {
        "اسم_المورد": s["supplier_name"], "الرصيد_الافتتاحي": str(s["opening_balance"]),
        "الرصيد_الختامي": str(s["closing_balance"]),
        "الحركات": [{"التاريخ": str(l.line_date), "البيان": l.description,
                      "مدين": str(l.debit), "دائن": str(l.credit), "الرصيد": str(l.running_balance)}
                     for l in s["lines"]],
    }


# ---------------------------------------------------------------- operations
ATTACHMENT_OWNER_KINDS = {
    "customer": "customer_id",
    "supplier": "supplier_id",
    "sale": "sales_invoice_id",
    "purchase": "purchase_invoice_id",
    "payment": "payment_id",
}


def _attachment_owner_id(company_id: int, owner_kind: str, owner_id: int, db: Session):
    """Resolve + validate the attachment's owner row (company-scoped)."""
    column = ATTACHMENT_OWNER_KINDS.get(owner_kind)
    if column is None:
        raise HTTPException(400, "نوع المرفق يجب أن يكون: customer أو supplier أو sale أو purchase أو payment.")
    model = {
        "customer": Customer, "supplier": Supplier,
        "sale": SalesInvoice, "purchase": PurchaseInvoice, "payment": Payment,
    }[owner_kind]
    row = db.query(model).filter(model.id == owner_id, model.company_id == company_id).one_or_none()
    if row is None:
        raise HTTPException(404, "المستند المرفق إليه غير موجود في هذه الشركة.")
    return column, owner_id


@scoped.post("/attachments/{owner_kind}/{owner_id}")
async def upload_attachment(
    company_id: int, owner_kind: str, owner_id: int,
    file: UploadFile = File(...),
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """رفع مرفق (صورة أو PDF) على عميل/مورد/فاتورة/دفعة.
    الملف يُخزَّن داخل قاعدة البيانات نفسها (BLOB) لأن قرص Render المجاني مؤقت."""
    column, resolved_id = _attachment_owner_id(company_id, owner_kind, owner_id, db)
    content = await file.read()
    if not content:
        raise HTTPException(400, "الملف فارغ.")
    if len(content) > MAX_ATTACHMENT_BYTES:
        raise HTTPException(400, "حجم الملف يتجاوز الحد المسموح (2.5 ميغابايت).")
    ctype = (file.content_type or "").lower().split(";")[0].strip()
    if ctype not in ALLOWED_CONTENT_TYPES:
        raise HTTPException(400, "يُسمح فقط بالصور (JPG/PNG/WEBP/GIF/HEIC) وملفات PDF.")
    att = Attachment(
        company_id=company_id,
        **{column: resolved_id},
        file_name=(file.filename or "attachment").strip()[:255] or "attachment",
        content_type=ctype,
        size_bytes=len(content),
        data=content,
    )
    db.add(att)
    db.commit()
    return {"id": att.id, "file_name": att.file_name, "content_type": att.content_type,
            "size_bytes": att.size_bytes}


@scoped.get("/attachments/{owner_kind}/{owner_id}")
def list_attachments(company_id: int, owner_kind: str, owner_id: int,
                     db: Session = Depends(get_db)):
    """قائمة مرفقات مستند معين (بدون محتوى الملف)."""
    column, _ = _attachment_owner_id(company_id, owner_kind, owner_id, db)
    rows = (db.query(Attachment)
            .filter(Attachment.company_id == company_id, getattr(Attachment, column) == owner_id)
            .order_by(Attachment.id.asc()).all())
    return [{"id": a.id, "file_name": a.file_name, "content_type": a.content_type,
             "size_bytes": a.size_bytes} for a in rows]


@scoped.get("/attachments/{owner_kind}/{owner_id}/{attachment_id}")
def download_attachment(company_id: int, owner_kind: str, owner_id: int, attachment_id: int,
                        db: Session = Depends(get_db)):
    """تنزيل محتوى المرفق (الملف الأصلي كما رُفع)."""
    column, _ = _attachment_owner_id(company_id, owner_kind, owner_id, db)
    att = (db.query(Attachment)
           .filter(Attachment.company_id == company_id,
                   getattr(Attachment, column) == owner_id,
                   Attachment.id == attachment_id)
           .one_or_none())
    if att is None:
        raise HTTPException(404, "المرفق غير موجود.")
    from urllib.parse import quote
    ascii_name = f"attachment-{att.id}.bin"
    arabic_name = quote(att.file_name)
    return Response(content=att.data, media_type=att.content_type, headers={
        "Content-Disposition": f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{arabic_name}",
    })


@scoped.delete("/attachments/{owner_kind}/{owner_id}/{attachment_id}")
def delete_attachment(company_id: int, owner_kind: str, owner_id: int, attachment_id: int,
                      record: CompanyUser = Depends(RoleChecker("record")),
                      db: Session = Depends(get_db)):
    """حذف مرفق (صلاحية تسجيل العمليات)."""
    column, _ = _attachment_owner_id(company_id, owner_kind, owner_id, db)
    att = (db.query(Attachment)
           .filter(Attachment.company_id == company_id,
                   getattr(Attachment, column) == owner_id,
                   Attachment.id == attachment_id)
           .one_or_none())
    if att is None:
        raise HTTPException(404, "المرفق غير موجود.")
    db.delete(att)
    db.commit()
    return {"status": "ok"}


@scoped.post("/operations/sale")
def op_sale(
    company_id: int, amount: Decimal, is_credit: bool = False, method: str = "cash",
    customer_id: Optional[int] = None, vat_amount: Decimal = Decimal("0"),
    product_id: Optional[int] = None, quantity: Decimal = Decimal("0"),
    unit_price: Optional[Decimal] = None,
    items_json: Optional[str] = None,
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    tax_doc_type: int = 1, tax_type: int = 1, schedule_type: int = 0,
    statement_type: int = 3,
    reference: Optional[str] = None,
    e_invoice_number: Optional[str] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """One sale. When product_id+quantity are given, the invoice records the
    line, stock is consumed at weighted-average cost, and the computed COGS is
    posted automatically — the caller never sends COGS (spec §9: engine only).
    Multi-line clients (the redesigned invoice screen) send `items_json`:
    [{"product_id", "quantity", "unit_price"}] — `amount` must equal the
    items' line_total sum, which the UI computes and shows."""
    try:
        items = None
        if items_json:
            items = _parse_items_json(items_json)
        elif product_id is not None:
            if quantity <= 0:
                raise AccountingError("كمية البيع يجب أن تكون أكبر من صفر.")
            item = {"product_id": product_id, "quantity": quantity}
            if unit_price is not None:
                item["unit_price"] = unit_price
            items = [item]
        # الفترة المقفولة بعد التقديم لا تُعدل — التصحيح بقيد عكس أو إشعار.
        from app.accounting.tax_returns import ensure_not_locked
        ensure_not_locked(db, company_id, date.today().strftime("%Y-%m"))
        invoice = record_sale(db, company_id=company_id, entry_date=date.today(), amount=amount,
                               is_credit=is_credit, method=method, customer_id=customer_id,
                               vat_amount=vat_amount, items=items,
                               withholding_kind=withholding_kind, withholding_rate=withholding_rate,
                               reference=reference, e_invoice_number=e_invoice_number,
                               tax={"tax_doc_type": tax_doc_type, "tax_type": tax_type,
                                    "schedule_type": schedule_type,
                                    "statement_type": statement_type})
        db.commit()
        return {"invoice_number": invoice.invoice_number, "invoice_id": invoice.id,
                "e_invoice_number": invoice.e_invoice_number,
                "withholding_amount": str(invoice.withholding_amount),
                "reference": invoice.reference, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


def _parse_items_json(raw: str) -> list[dict]:
    """Parse the mobile client's items payload. Values arrive as strings via
    query params; numbers are coerced so record_sale can validate them.
    Each row is either a catalog line {"product_id", "quantity", "unit_price",
    "description"?} or a free-text service line {"name", "quantity",
    "unit_price"} without a product_id (مكتب يبيع خدمات بدون أصناف معرّفة)."""
    import json
    try:
        rows = json.loads(raw)
        assert isinstance(rows, list) and rows
    except Exception:
        raise AccountingError("بنود الفاتورة غير صالحة.")
    parsed = []
    for r in rows:
        try:
            raw_pid = r.get("product_id")
            name = str(r.get("name") or "").strip()
            desc = str(r.get("description") or "").strip()
            row: dict = {
                "quantity": Decimal(str(r["quantity"])),
                "unit_price": Decimal(str(r["unit_price"])),
            }
            # حقول الإقرار الضريبي لكل بند (اختيارية — تُغذّي التصدير فقط).
            for key in ("product_code", "unit_of_measure", "tax_rate",
                        "commodity_type_code", "statement_type", "discount_amount"):
                if r.get(key) not in (None, ""):
                    row[key] = r[key]
            if raw_pid is not None and str(raw_pid).strip() not in ("", "None", "null"):
                row["product_id"] = int(raw_pid)
                if desc:
                    row["description"] = desc[:200]
            else:
                # service line: the free text IS the line (fallback to description)
                label = name or desc
                if not label:
                    raise AccountingError("بند بدون صنف يحتاج وصفًا مكتوبًا.")
                row["description"] = label[:200]
            parsed.append(row)
        except AccountingError:
            raise
        except Exception:
            raise AccountingError("بنود الفاتورة غير صالحة.")
    return parsed


@scoped.patch("/operations/sales-invoices/{invoice_id}/e-invoice-number")
def set_e_invoice_number(
    company_id: int, invoice_id: int, value: str = Query(...),
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    """تعديل رقم الفاتورة الإلكترونية (internalId) — مسموح قبل الاعتماد بس.

    بعد تقديم إقرار ض.ق.م بتاع فترة الفاتورة، الفاتورة كلها مقفولة (زي أي
    تعديل تاني على مستندات الفترة)، والتعديل يرجع برسالة القفل.
    الرقم فريد داخل الشركة، ومايتقبلش قيمة على شكل الترقيم الداخلي.
    """
    from app.accounting.numbering import e_invoice_number_error
    from app.accounting.tax_returns import TaxReturnError, ensure_not_locked

    invoice = (
        db.query(SalesInvoice)
        .filter(SalesInvoice.id == invoice_id, SalesInvoice.company_id == company_id)
        .one_or_none()
    )
    if invoice is None:
        raise HTTPException(404, "الفاتورة غير موجودة في هذه الشركة.")
    if invoice.status == DocumentStatus.VOIDED:
        raise HTTPException(400, "الفاتورة ملغاة — الرقم الإلكتروني مايتعدلش.")
    try:
        ensure_not_locked(db, company_id, invoice.invoice_date.strftime("%Y-%m"))
    except TaxReturnError as e:
        raise HTTPException(400, str(e))

    problem = e_invoice_number_error(db, company_id, value, exclude_id=invoice.id)
    if problem:
        raise HTTPException(409, problem)

    before = invoice.e_invoice_number
    invoice.e_invoice_number = value.strip()
    db.add(AuditLog(company_id=company_id, user_id=record.user_id,
                    action="edit_e_invoice_number", entity_type="sales_invoice",
                    entity_id=invoice.id, old_value=before,
                    new_value=invoice.e_invoice_number))
    db.commit()
    return {"invoice_id": invoice.id, "invoice_number": invoice.invoice_number,
            "e_invoice_number": invoice.e_invoice_number, "status": "ok"}


@scoped.post("/operations/purchase")
def op_purchase(
    company_id: int, amount: Decimal, is_credit: bool = False, method: str = "cash",
    supplier_id: Optional[int] = None, goes_to_inventory: bool = False,
    vat_amount: Decimal = Decimal("0"),    product_id: Optional[int] = None,
    quantity: Decimal = Decimal("0"),
    items_json: Optional[str] = None,
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    supplier_invoice_no: Optional[str] = None,
    tax_doc_type: int = 1, statement_type: int = 1,
    destination: str = "inventory",
    wht_nature_code: Optional[int] = None, wht_deduction_type_code: Optional[int] = None,
    reference: Optional[str] = None,
    apply_vat: bool = True,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """One purchase. With product_id+quantity, stock is received at
    amount/quantity as unit cost and the weighted average is re-computed.
    Multi-line clients (the redesigned invoice screen) send `items_json` —
    same shape as the sale endpoint; items force the purchase into inventory
    and must sum to `amount` (per-line discounts are already baked into the
    unit prices the client sends)."""
    try:
        items = None
        if items_json:
            goes_to_inventory = True  # named products physically arrive
            items = _parse_items_json(items_json)
        elif product_id is not None:
            if quantity <= 0:
                raise AccountingError("كمية الشراء يجب أن تكون أكبر من صفر.")
            goes_to_inventory = True  # a named product physically arrives → inventory
            items = [{"product_id": product_id, "quantity": quantity,
                      "unit_price": (amount / quantity).quantize(Decimal("0.01"))}]
        from app.accounting.tax_returns import ensure_not_locked
        ensure_not_locked(db, company_id, date.today().strftime("%Y-%m"))
        invoice = record_purchase(db, company_id=company_id, entry_date=date.today(), amount=amount,
                                   is_credit=is_credit, method=method, supplier_id=supplier_id,
                                   vat_amount=vat_amount, goes_to_inventory=goes_to_inventory,
                                   items=items,
                                   withholding_kind=withholding_kind, withholding_rate=withholding_rate,
                                   supplier_invoice_no=supplier_invoice_no,
                                   reference=reference,
                                   apply_vat=apply_vat,
                                   tax={"tax_doc_type": tax_doc_type, "tax_type": 1,
                                        "schedule_type": 0, "statement_type": statement_type,
                                        "destination": destination,
                                        "wht_nature_code": wht_nature_code,
                                        "wht_deduction_type_code": wht_deduction_type_code})
        db.commit()
        return {"invoice_number": invoice.invoice_number, "invoice_id": invoice.id,
                "withholding_amount": str(invoice.withholding_amount),
                "reference": invoice.reference, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/customer-payment")
def op_customer_payment(
    company_id: int, amount: Decimal, customer_id: int, method: str = "cash",
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    withholding_base: Optional[Decimal] = None,
    invoice_id: Optional[int] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """تحصيل من عميل — الخصم والإضافة بيتحسب هنا وقت التحصيل (البند 5)."""
    try:
        payment = record_customer_payment(
            db, company_id=company_id, entry_date=date.today(),
            amount=amount, customer_id=customer_id, method=method,
            withholding_kind=withholding_kind, withholding_rate=withholding_rate,
            withholding_base=withholding_base, invoice_id=invoice_id)
        db.commit()
        return {"payment_id": payment.id, "status": "ok",
                "withholding_allowed": withholding_allowed(
                    db.query(Company).filter(Company.id == company_id).one(),
                    "sale")}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/supplier-payment")
def op_supplier_payment(
    company_id: int, amount: Decimal, supplier_id: int, method: str = "cash",
    withholding_kind: Optional[str] = None,
    withholding_rate: Optional[Decimal] = None,
    withholding_base: Optional[Decimal] = None,
    wht_nature_code: Optional[int] = None,
    wht_deduction_type_code: Optional[int] = None,
    invoice_id: Optional[int] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """سداد لمورد — الخصم والإضافة بيتحسب هنا وقت السداد (البند 5)."""
    try:
        payment = record_supplier_payment(
            db, company_id=company_id, entry_date=date.today(),
            amount=amount, supplier_id=supplier_id, method=method,
            withholding_kind=withholding_kind, withholding_rate=withholding_rate,
            withholding_base=withholding_base,
            wht_nature_code=wht_nature_code,
            wht_deduction_type_code=wht_deduction_type_code,
            invoice_id=invoice_id)
        db.commit()
        return {"payment_id": payment.id, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


# ------------------------------------------------- إلغاء فاتورة (البند 2)
@scoped.post("/operations/sales-invoices/{invoice_id}/cancel")
def cancel_sales_invoice(
    company_id: int, invoice_id: int, body: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """إلغاء فاتورة بيع → إشعار دائن + قيد عكسي + عكس المخزون (البند 2)."""
    from app.accounting.cancellation import cancel_invoice, CancellationError
    if membership.role not in ("owner", "accountant"):
        raise HTTPException(403, "إلغاء الفاتورة للمالك والمحاسب فقط.")
    try:
        result = cancel_invoice(
            db, company_id=company_id, kind="sale", invoice_id=invoice_id,
            reason=str(body.get("reason") or ""), user_id=membership.user_id)
        db.add(AuditLog(
            company_id=company_id, user_id=membership.user_id,
            action="cancel_invoice", entity_type="sales_invoice",
            entity_id=invoice_id,
            new_value=f"{result['notice_number']}:{result['period']}",
        ))
        db.commit()
        return {"status": "ok", **result}
    except CancellationError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/purchase-invoices/{invoice_id}/cancel")
def cancel_purchase_invoice(
    company_id: int, invoice_id: int, body: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """إلغاء فاتورة شراء → إشعار مدين + قيد عكسي + عكس المخزون (البند 2)."""
    from app.accounting.cancellation import cancel_invoice, CancellationError
    if membership.role not in ("owner", "accountant"):
        raise HTTPException(403, "إلغاء الفاتورة للمالك والمحاسب فقط.")
    try:
        result = cancel_invoice(
            db, company_id=company_id, kind="purchase", invoice_id=invoice_id,
            reason=str(body.get("reason") or ""), user_id=membership.user_id)
        db.add(AuditLog(
            company_id=company_id, user_id=membership.user_id,
            action="cancel_invoice", entity_type="purchase_invoice",
            entity_id=invoice_id,
            new_value=f"{result['notice_number']}:{result['period']}",
        ))
        db.commit()
        return {"status": "ok", **result}
    except CancellationError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/expense")
def op_expense(
    company_id: int, amount: Decimal, method: str = "cash",
    expense_account_code: str = SystemAccountCode.UNCATEGORIZED_EXPENSE.value,
    notes: Optional[str] = None,
    custom_label: Optional[str] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """مصروف: إما على حساب جاهز من دليل الحسابات (كهرباء/مياه/مرتبات…)
    أو «مصروف مخصص» — يُنشئ حساب 6xxx جديد باسم حر يكتبه المستخدم (مرة واحدة،
    ثم يظهر في دليل الحسابات والتقارير كحساب دائم)."""
    try:
        if custom_label and custom_label.strip():
            expense_account_code = _get_or_create_expense_account(
                db, company_id, custom_label.strip())
        expense = record_expense(db, company_id=company_id, entry_date=date.today(), amount=amount,
                                  expense_account_code=expense_account_code, method=method, notes=notes)
        db.commit()
        return {"expense_id": expense.id, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


def _get_or_create_expense_account(db: Session, company_id: int, label: str) -> str:
    """ابحث عن حساب مصروف 6xxx بهذا الاسم، أو أنشئه بأول كود متاح 6701..6899.
    لا يسمح بتكرار الاسم لنفس الشركة — الحساب دائم ويظهر في التقارير."""
    from app.models.accounts import Account, AccountType
    existing = (db.query(Account)
                .filter(Account.company_id == company_id,
                        Account.name_ar == label,
                        Account.code.like("6%"),
                        Account.is_postable.is_(True))
                .one_or_none())
    if existing is not None:
        return existing.code
    exp_type = db.query(AccountType).filter(AccountType.code == "EXPENSE").one()
    taken = {a.code for a in db.query(Account).filter(
        Account.company_id == company_id, Account.code.like("6%")).all()}
    for n in range(6701, 6900):
        code = str(n)
        if code not in taken:
            account = Account(company_id=company_id, code=code, name_ar=label,
                              name_en=label, account_type_id=exp_type.id, is_system=False)
            db.add(account)
            db.flush()
            return code
    raise AccountingError("لا توجد أكواد متاحة لمصروف مخصص جديد.")


@scoped.post("/operations/capital")
def op_capital(
    company_id: int, amount: Decimal, method: str = "cash",
    assets_amount: Decimal = Decimal("0"),
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    try:
        entry = AccountingService.create_capital(
            db, company_id=company_id, entry_date=date.today(),
            amount=amount, method=method, assets_amount=assets_amount,
            # تأسيس الشركة: وصف يوضّح مكوّنات رأس المال (نقدية + أصول مقدمة).
            description=("رأس مال افتتاحي (نقدية + أصول)" if assets_amount > 0
                         else "إيداع رأس مال"),
        )
        db.commit()
        return {"journal_entry_id": entry.id, "status": "ok",
                "total": str(amount + assets_amount),
                "cash_amount": str(amount), "assets_amount": str(assets_amount)}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/owner-withdrawal")
def op_owner_withdrawal(
    company_id: int, amount: Decimal, method: str = "cash",
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    try:
        entry = AccountingService.create_owner_withdrawal(db, company_id=company_id, entry_date=date.today(),
                                                            amount=amount, method=method)
        db.commit()
        return {"journal_entry_id": entry.id, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/operations/transfer")
def op_transfer(
    company_id: int, amount: Decimal, from_code: str, to_code: str,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    allowed = {SystemAccountCode.CASH.value, SystemAccountCode.BANK.value}
    if from_code not in allowed or to_code not in allowed:
        raise HTTPException(
            400,
            "التحويل مسموح بين الخزينة (1100) والبنك (1200) فقط — "
            "لا يمكن اختيار أصل ثابت أو مصروف كوجهة.",
        )
    try:
        entry = AccountingService.create_transfer(db, company_id=company_id, entry_date=date.today(),
                                                    amount=amount, from_code=from_code, to_code=to_code)
        db.commit()
        return {"journal_entry_id": entry.id, "status": "ok"}
    except Exception as e:
        _friendly_error(e, db)


# ---------------------------------------------------------------- reports
@scoped.get("/reports/trial-balance")
def report_trial_balance(company_id: int, db: Session = Depends(get_db)):
    tb = trial_balance(db, company_id)
    return {
        "is_balanced": tb["is_balanced"], "total_debit": str(tb["total_debit"]), "total_credit": str(tb["total_credit"]),
        "rows": [{"code": r.code, "name_ar": r.name_ar, "debit": str(r.total_debit),
                  "credit": str(r.total_credit), "balance": str(r.balance)} for r in tb["rows"]],
    }


@scoped.get("/reports/balance-sheet")
def report_balance_sheet(company_id: int, db: Session = Depends(get_db)):
    bs = balance_sheet(db, company_id)
    return {k: (str(v) if isinstance(v, Decimal) else v) for k, v in bs.items()}


@scoped.get("/reports/profit-and-loss")
def report_profit_and_loss(company_id: int, db: Session = Depends(get_db)):
    pl = profit_and_loss(db, company_id)
    return {k: str(v) for k, v in pl.items()}


@scoped.get("/reports/general-ledger")
def report_general_ledger(company_id: int, account_code: str,
                           start: Optional[date] = None, end: Optional[date] = None,
                           db: Session = Depends(get_db)):
    """spec §22: دفتر الأستاذ لحساب واحد، من القيود مباشرة مع رصيد متحرك."""
    try:
        gl = general_ledger(db, company_id, account_code, start=start, end=end)
    except ValueError:
        raise HTTPException(404, "الحساب غير موجود.")
    return {
        "account_code": gl["account_code"], "account_name": gl["account_name"],
        "opening_balance": str(gl["opening_balance"]), "closing_balance": str(gl["closing_balance"]),
        "total_debit": str(gl["total_debit"]), "total_credit": str(gl["total_credit"]),
        "lines": [{"date": str(l.entry_date), "description": l.description,
                   "reference_type": l.reference_type, "debit": str(l.debit),
                   "credit": str(l.credit), "balance": str(l.running_balance)}
                  for l in gl["lines"]],
    }


@scoped.get("/reports/cash-flow")
def report_cash_flow(company_id: int, start: Optional[date] = None, end: Optional[date] = None,
                     db: Session = Depends(get_db)):
    """حركة النقدية (الخزينة + البنك) لفترة محددة، من القيود مباشرة."""
    cf = cash_flow(db, company_id, start=start, end=end)
    return {
        "opening": str(cf["opening"]), "inflow": str(cf["inflow"]),
        "outflow": str(cf["outflow"]), "net": str(cf["net"]), "closing": str(cf["closing"]),
        "by_reference": [{"reference_type": r["reference_type"], "inflow": str(r["inflow"]),
                          "outflow": str(r["outflow"])} for r in cf["by_reference"]],
    }


@scoped.get("/reports/vat")
def report_vat(company_id: int, start: Optional[date] = None, end: Optional[date] = None,
               db: Session = Depends(get_db)):
    """spec §33: المحصّل - المدفوع = الصافي المستحق، من حسابات VAT في القيود."""
    vat = vat_report(db, company_id, start=start, end=end)
    return {k: str(v) for k, v in vat.items()}


# ---------------------------------------------------------------- detailed reports (Phase 6)
@scoped.get("/reports/sales")
def report_sales(company_id: int, start: Optional[date] = None, end: Optional[date] = None,
                 period: Optional[str] = None, by_item: bool = False,
                 db: Session = Depends(get_db)):
    """تقرير المبيعات التفصيلي. فترات سريعة period=today|month|year،
    و by_item=true يعيد التقرير مجمّعًا على أساس الصنف (بالعدد والكمية والقيمة)."""
    start, end = _period_bounds(period, start, end)
    if by_item:
        rep = sales_by_item(db, company_id, start, end)
        return {"rows": rep["rows"], "totals": {"total": str(rep["total"])},
                "period": period, "start": str(start) if start else None,
                "end": str(end) if end else None}
    rep = sales_report(db, company_id, start, end)
    return {
        "rows": [{"invoice_number": r.invoice_number,
                  "e_invoice_number": r.e_invoice_number,
                  "eta_uuid": r.eta_uuid,
                  "invoice_date": str(r.invoice_date),
                  "customer_name": r.customer_name, "is_credit": r.is_credit,
                  "payment_method": r.payment_method, "subtotal": str(r.subtotal),
                  "vat_amount": str(r.vat_amount), "total": str(r.total)} for r in rep["rows"]],
        "lines": {inv: [{"product_name": l.product_name, "quantity": str(l.quantity),
                         "unit_price": str(l.unit_price), "line_total": str(l.line_total)}
                        for l in lines]
                  for inv, lines in rep["lines"].items()},
        "totals": {k: (str(v) if isinstance(v, Decimal) else v) for k, v in rep["totals"].items()},
    }


@scoped.get("/reports/purchases")
def report_purchases(company_id: int, start: Optional[date] = None, end: Optional[date] = None,
                     period: Optional[str] = None, by_item: bool = False,
                     db: Session = Depends(get_db)):
    """تقرير المشتريات التفصيلي. فترات سريعة period=today|month|year،
    و by_item=true يعيد التقرير مجمّعًا على أساس الصنف."""
    start, end = _period_bounds(period, start, end)
    if by_item:
        rep = purchases_by_item(db, company_id, start, end)
        return {"rows": rep["rows"], "totals": {"total": str(rep["total"])},
                "period": period, "start": str(start) if start else None,
                "end": str(end) if end else None}
    rep = purchases_report(db, company_id, start, end)
    return {
        "rows": [{"invoice_number": r.invoice_number, "invoice_date": str(r.invoice_date),
                  "supplier_name": r.supplier_name, "is_credit": r.is_credit,
                  "payment_method": r.payment_method, "subtotal": str(r.subtotal),
                  "vat_amount": str(r.vat_amount), "total": str(r.total),
                  "supplier_invoice_no": r.supplier_invoice_no} for r in rep["rows"]],
        "lines": {inv: [{"product_name": l.product_name, "quantity": str(l.quantity),
                         "unit_price": str(l.unit_price), "line_total": str(l.line_total)}
                        for l in lines]
                  for inv, lines in rep["lines"].items()},
        "totals": {k: (str(v) if isinstance(v, Decimal) else v) for k, v in rep["totals"].items()},
    }


def _period_bounds(period: Optional[str], start: Optional[date],
                   end: Optional[date]) -> tuple[Optional[date], Optional[date]]:
    """فترات التقارير السريعة من التطبيق: today / month / year —
    التواريخ الصريحة تتفوق دائمًا عند ورودها معًا."""
    if start is not None and end is not None:
        return start, end
    today = date.today()
    if period == "today":
        return today, today
    if period == "month":
        return today.replace(day=1), today
    if period == "year":
        return today.replace(month=1, day=1), today
    return start, end


@scoped.get("/reports/inventory")
def report_inventory(company_id: int, db: Session = Depends(get_db)):
    """تقرير المخزون: الكميات والقيمة بتكلفة المتوسط المرجح + القيمة البيعية (بند 39)."""
    _ensure_stock_on(db, company_id)
    rep = inventory_report(db, company_id)
    return {
        "rows": [{"product_id": r.product_id, "name": r.name, "sku": r.sku, "unit": r.unit,
                  "current_stock": str(r.current_stock), "avg_cost": str(r.avg_cost),
                  "selling_price": str(r.selling_price), "stock_value": str(r.stock_value),
                  "retail_value": str(r.retail_value), "minimum_stock": str(r.minimum_stock),
                  "is_low": r.is_low, "is_out": r.is_out} for r in rep["rows"]],
        "totals": {k: (str(v) if isinstance(v, Decimal) else v) for k, v in rep["totals"].items()},
    }


@scoped.get("/reports/expenses")
def report_expenses(company_id: int, start: Optional[date] = None, end: Optional[date] = None,
                    period: Optional[str] = None,
                    db: Session = Depends(get_db)):
    """تقرير المصروفات مجمّعة على حسابات المصروفات (بنود المصروف) —
    مع فترات سريعة period=today|month|year."""
    start, end = _period_bounds(period, start, end)
    rep = expense_report(db, company_id, start, end)
    return {"rows": [{"code": r["code"], "name_ar": r["name_ar"], "amount": str(r["amount"])}
                     for r in rep["rows"]],
            "total": str(rep["total"])}


@scoped.get("/reports/undocumented-expenses")
def report_undocumented_expenses(
    company_id: int, start: Optional[date] = None, end: Optional[date] = None,
    period: Optional[str] = None, supplier_id: Optional[int] = None,
    db: Session = Depends(get_db)):
    """تقرير داخلي (مش إقرار): المصروفات غير المؤيدة بمستندات — موردين
    «بدون فاتورة». من القيود نفسها، والإجمالي يُضاف لصافي الربح عند حساب
    ضريبة الدخل لأنها غير قابلة للخصم."""
    from app.accounting.detailed_reports import undocumented_expense_report
    start, end = _period_bounds(period, start, end)
    rep = undocumented_expense_report(db, company_id, start, end)
    rows = rep["rows"]
    if supplier_id is not None:
        name = (
            db.query(Supplier.name)
            .filter(Supplier.id == supplier_id, Supplier.company_id == company_id)
            .scalar()
        )
        rows = [r for r in rows if r["supplier"] == (name or "")]
    return {
        "rows": [{"date": str(r["date"] or ""), "supplier": r["supplier"],
                  "description": r["description"], "amount": str(r["amount"]),
                  "paid_from": r["paid_from"],
                  "journal_entry_id": r["journal_entry_id"],
                  "invoice_id": r["invoice_id"]} for r in rows],
        "by_supplier": [{"name": n, "amount": str(a)}
                        for n, a in sorted(rep["by_supplier"].items())],
        "by_month": [{"month": m, "amount": str(a)}
                     for m, a in sorted(rep["by_month"].items())],
        "total": str(rep["total"]),
        "note": rep["note"],
    }


@scoped.get("/reports/undocumented-expenses/export")
def export_undocumented_expenses(
    company_id: int, fmt: str = "xlsx", start: Optional[date] = None,
    end: Optional[date] = None, period: Optional[str] = None,
    membership: CompanyUser = Depends(RoleChecker("export")),
    db: Session = Depends(get_db)):
    """Excel/PDF لتقرير المصروفات غير المؤيدة."""
    start, end = _period_bounds(period, start, end)
    spec = EXPORTS["undocumented"](db, company_id, start, end)
    if fmt.lower() in ("excel", "xlsx"):
        body = build_xlsx(spec.title, spec.subtitle, spec.sheets)
        media = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        ext = "xlsx"
    else:
        body = build_pdf(spec.title, spec.subtitle, spec.headers, spec.rows, spec.totals)
        media = "application/pdf"
        ext = "pdf"
    ascii_name = f"{spec.file_name}-{date.today().isoformat()}.{ext}"
    arabic_name = quote(f"{spec.display_name}-{date.today().isoformat()}.{ext}")
    return Response(content=body, media_type=media, headers={
        "Content-Disposition": (
            f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{arabic_name}"
        ),
        "Content-Type": media,
    })


# ---------------------------------------------------------------- fiscal years (spec: financial_years)
@scoped.get("/fiscal-years")
def list_fiscal_years(company_id: int, db: Session = Depends(get_db)):
    """قائمة السنوات المالية — تُنشأ السنة الحالية تلقائيًا إن لم توجد (idempotent)."""
    _ensure_current_financial_year(db, company_id)
    db.commit()
    rows = (db.query(FinancialYear).filter(FinancialYear.company_id == company_id)
            .order_by(FinancialYear.start_date.desc()).all())
    return [{"id": f.id, "name": f.name, "start_date": str(f.start_date),
             "end_date": str(f.end_date), "is_closed": bool(f.is_closed)} for f in rows]


# ---------------------------------------------------------------- fixed assets (spec: fixed_assets)
@scoped.get("/assets")
def list_fixed_assets(company_id: int, db: Session = Depends(get_db)):
    """سجل الأصول الثابتة المسجلة (جدول حقيقي) — الحركة المحاسبية نفسها في القيود."""
    rows = (db.query(FixedAsset).filter(FixedAsset.company_id == company_id,
                                        FixedAsset.deleted_at.is_(None))
            .order_by(FixedAsset.acquisition_date.desc(), FixedAsset.id.desc()).all())
    return [{"id": a.id, "name": a.name, "notes": a.notes,
             "acquisition_date": str(a.acquisition_date), "cost": str(a.cost),
             "from_code": a.from_code, "journal_entry_id": a.journal_entry_id} for a in rows]


@scoped.post("/assets")
def create_fixed_asset(
    company_id: int, name: str, cost: Decimal, from_code: str = "1100",
    notes: Optional[str] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    """تسجيل أصل ثابت: جدول fixed_assets + قيد حقيقي (الأصل مدين / الخزينة أو البنك دائن)
    في نفس المعاملة — الأصل يظهر فورًا في دفتر الأستاذ وكشف حركاته."""
    from_code = from_code.strip()
    if from_code not in (SystemAccountCode.CASH.value, SystemAccountCode.BANK.value):
        raise HTTPException(400, "يجب سحب تكلفة الأصل من الخزينة (1100) أو البنك (1200) فقط.")
    if not name.strip():
        raise HTTPException(400, "اسم الأصل مطلوب.")
    if cost <= 0:
        raise HTTPException(400, "تكلفة الأصل يجب أن تكون أكبر من صفر.")
    try:
        entry = AccountingService.create_transfer(
            db, company_id=company_id, entry_date=date.today(), amount=cost,
            from_code=from_code, to_code="1500",
            description=f"شراء أصل ثابت: {name.strip()}",
        )
        asset = FixedAsset(
            company_id=company_id, name=name.strip(), notes=notes,
            acquisition_date=date.today(), cost=cost, from_code=from_code,
            journal_entry_id=entry.id,
        )
        db.add(asset)
        db.commit()
        return {"id": asset.id, "name": asset.name, "journal_entry_id": entry.id}
    except Exception as e:
        _friendly_error(e, db)


# ---------------------------------------------------------------- bank accounts (spec: bank_accounts)
@scoped.get("/bank-accounts")
def list_bank_accounts(company_id: int, db: Session = Depends(get_db)):
    """البنوك المسجلة للشركة (حساب 1200 في الدليل يبقى مصدر الرصيد المحاسبي)."""
    rows = (db.query(BankAccount).filter(BankAccount.company_id == company_id,
                                         BankAccount.deleted_at.is_(None))
            .order_by(BankAccount.id.asc()).all())
    return [{"id": b.id, "name": b.name, "account_number": b.account_number,
             "iban": b.iban, "branch": b.branch, "notes": b.notes} for b in rows]


@scoped.post("/bank-accounts")
def create_bank_account(
    company_id: int, name: str, account_number: Optional[str] = None,
    iban: Optional[str] = None, branch: Optional[str] = None,
    notes: Optional[str] = None,
    record: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db)):
    if not name.strip():
        raise HTTPException(400, "اسم البنك مطلوب.")
    bank = BankAccount(company_id=company_id, name=name.strip(),
                       account_number=(account_number or None),
                       iban=(iban or None), branch=(branch or None), notes=notes)
    db.add(bank)
    db.commit()
    return {"id": bank.id, "name": bank.name}


# ---------------------------------------------------------------- cash / bank transaction ledgers (spec)
@scoped.get("/cash-transactions")
def list_cash_transactions(company_id: int, start: Optional[date] = None,
                           end: Optional[date] = None, db: Session = Depends(get_db)):
    """كشف حركات الخزينة (1100) من جدول cash_transactions — يُبنى تلقائيًا
    من كل قيد مسّ الخزينة، فلا يمكن أن يختلف عن القيود أبدًا."""
    q = (db.query(CashTransaction).filter(CashTransaction.company_id == company_id))
    if start is not None:
        q = q.filter(CashTransaction.txn_date >= start)
    if end is not None:
        q = q.filter(CashTransaction.txn_date <= end)
    rows = q.order_by(CashTransaction.txn_date.asc(), CashTransaction.id.asc()).all()
    return [{"id": t.id, "date": str(t.txn_date), "direction": t.direction,
             "amount": str(t.amount), "description": t.description,
             "reference_type": t.reference_type, "journal_entry_id": t.journal_entry_id}
            for t in rows]


@scoped.get("/bank-transactions")
def list_bank_transactions(company_id: int, start: Optional[date] = None,
                           end: Optional[date] = None, db: Session = Depends(get_db)):
    """كشف حركات البنك (1200) من جدول bank_transactions — mirror تلقائي من القيود."""
    q = (db.query(BankTransaction).filter(BankTransaction.company_id == company_id))
    if start is not None:
        q = q.filter(BankTransaction.txn_date >= start)
    if end is not None:
        q = q.filter(BankTransaction.txn_date <= end)
    rows = q.order_by(BankTransaction.txn_date.asc(), BankTransaction.id.asc()).all()
    return [{"id": t.id, "date": str(t.txn_date), "direction": t.direction,
             "amount": str(t.amount), "description": t.description,
             "reference_type": t.reference_type, "journal_entry_id": t.journal_entry_id}
            for t in rows]


# ---------------------------------------------------------------- team (Phase 7, صلاحيات المستخدمين)
@scoped.get("/team")
def list_team(company_id: int, db: Session = Depends(get_db)):
    """أعضاء الشركة وأدوارهم — يظهر لكل الأعضاء (الشفافية)، الإدارة للمالك فقط."""
    rows = (
        db.query(CompanyUser, User)
        .join(User, User.id == CompanyUser.user_id)
        .filter(CompanyUser.company_id == company_id)
        .order_by(CompanyUser.id.asc())
        .all()
    )
    return [
        {"user_id": u.id, "full_name": u.full_name, "phone": u.phone,
         "role": cu.role, "is_you": False}
        for cu, u in rows
    ]


@scoped.post("/team/add")
def add_team_member(
    company_id: int,
    phone: str,
    role: str = "staff",
    membership: CompanyUser = Depends(RoleChecker("manage_team")),
    db: Session = Depends(get_db),
):
    """إضافة مستخدم مسجّل (برقم هاتفه) إلى الشركة بدور محدد. المالك فقط."""
    if role not in ROLE_PERMISSIONS:
        raise HTTPException(400, "الدور يجب أن يكون: owner أو accountant أو staff.")
    if membership.role == "owner" and role == "owner":
        # Adding another owner is allowed, but never demote the last owner
        # implicitly here — owners are managed via /team/role.
        pass
    user = db.query(User).filter(User.phone == phone.strip()).one_or_none()
    if user is None:
        raise HTTPException(404, "لا يوجد مستخدم مسجّل بهذا الرقم. اطلب منه إنشاء حساب أولًا.")
    existing = (
        db.query(CompanyUser)
        .filter(CompanyUser.company_id == company_id, CompanyUser.user_id == user.id)
        .one_or_none()
    )
    if existing is not None:
        raise HTTPException(400, "هذا المستخدم عضو في الشركة بالفعل.")
    db.add(CompanyUser(company_id=company_id, user_id=user.id, role=role))
    db.commit()
    return {"status": "ok", "user_id": user.id, "full_name": user.full_name, "role": role}


@scoped.post("/team/role")
def change_member_role(
    company_id: int,
    user_id: int,
    role: str,
    membership: CompanyUser = Depends(RoleChecker("manage_team")),
    db: Session = Depends(get_db),
):
    """تغيير دور عضو موجود. لا يمكن للمالك تغيير دوره هو آخر مالك فيترك الشركة بلا مالك."""
    if role not in ROLE_PERMISSIONS:
        raise HTTPException(400, "الدور يجب أن يكون: owner أو accountant أو staff.")
    target = (
        db.query(CompanyUser)
        .filter(CompanyUser.company_id == company_id, CompanyUser.user_id == user_id)
        .one_or_none()
    )
    if target is None:
        raise HTTPException(404, "العضو غير موجود في هذه الشركة.")
    if target.user_id == membership.user_id and target.role == "owner" and role != "owner":
        owners = (
            db.query(CompanyUser)
            .filter(CompanyUser.company_id == company_id, CompanyUser.role == "owner")
            .count()
        )
        if owners <= 1:
            raise HTTPException(400, "لا يمكن إزالة دور المالك — أنت المالك الوحيد.")
    target.role = role
    db.commit()
    return {"status": "ok", "user_id": user_id, "role": role}


@scoped.post("/team/remove")
def remove_team_member(
    company_id: int,
    user_id: int,
    membership: CompanyUser = Depends(RoleChecker("manage_team")),
    db: Session = Depends(get_db),
):
    """إزالة عضو من الشركة. حماية آخر مالك من إزالة نفسه بالخطأ."""
    target = (
        db.query(CompanyUser)
        .filter(CompanyUser.company_id == company_id, CompanyUser.user_id == user_id)
        .one_or_none()
    )
    if target is None:
        raise HTTPException(404, "العضو غير موجود في هذه الشركة.")
    if target.role == "owner":
        owners = (
            db.query(CompanyUser)
            .filter(CompanyUser.company_id == company_id, CompanyUser.role == "owner")
            .count()
        )
        if owners <= 1:
            raise HTTPException(400, "لا يمكن إزالة المالك الوحيد للشركة.")
    db.delete(target)
    db.commit()
    return {"status": "ok"}


@scoped.get("/team/me")
def my_membership(
    company_id: int,
    membership: CompanyUser = Depends(verify_company_access),
):
    """دور المستخدم الحالي في هذه الشركة — لتخصيص الواجهة حسب الصلاحية."""
    return {"role": membership.role, "permissions": sorted(ROLE_PERMISSIONS.get(membership.role, set()))}


# ---------------------------------------------------------------- notifications (Phase 7, التنبيهات)
@scoped.get("/notifications")
def notifications(company_id: int, db: Session = Depends(get_db)):
    """تنبيهات عملية بسيطة: أصناف تحت حد الطلب أو نافدة، وأرصدة عملاء مستحقة،
    وموردون مستحق لهم — من البيانات الحقيقية مباشرة (بند 84).
    العناصر العاجلة أولًا: النافد (خطأ) ثم المنخفض (تحذير) ثم المستحق للتحصيل."""
    alerts: list[dict] = []

    # 1) المخزون: النافد ثم المنخفض
    products = (
        db.query(Product)
        .filter(Product.company_id == company_id, Product.deleted_at.is_(None))
        .all()
    )
    for p in products:
        stock = float(p.current_stock or 0)
        minimum = float(p.minimum_stock or 0)
        if minimum <= 0:
            continue
        if stock <= 0:
            alerts.append({
                "kind": "stock_out", "severity": "error", "icon": "warning",
                "title": f"نفد الرصيد: {p.name}",
                "body": f"الرصيد الحالي صفر (الحد الأدنى {AppFmt_num(minimum)}).",
            })
        elif stock <= minimum:
            alerts.append({
                "kind": "stock_low", "severity": "warning", "icon": "warning",
                "title": f"رصيد منخفض: {p.name}",
                "body": f"الرصيد {AppFmt_num(stock)} — الحد الأدنى {AppFmt_num(minimum)}.",
            })

    # 2) العملاء المستحق لنا لديهم
    from app.models.journal import JournalEntryLine, JournalEntry
    from app.models.accounts import Account
    from app.models.parties import Customer as CustomerModel, Supplier as SupplierModel

    ar_rows = (
        db.query(JournalEntryLine.customer_id, CustomerModel.name,
                 func.coalesce(func.sum(JournalEntryLine.debit) - func.sum(JournalEntryLine.credit), 0))
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .join(Account, Account.id == JournalEntryLine.account_id)
        .join(CustomerModel, CustomerModel.id == JournalEntryLine.customer_id)
        .filter(
            JournalEntry.company_id == company_id,
            JournalEntryLine.customer_id.isnot(None),
            Account.code == SystemAccountCode.ACCOUNTS_RECEIVABLE.value,
        )
        .group_by(JournalEntryLine.customer_id, CustomerModel.name)
        .all()
    )
    for cid, name, net in ar_rows:
        balance = float(net or 0)
        if balance > 0:
            alerts.append({
                "kind": "receivable", "severity": "info", "icon": "person",
                "title": f"مستحق للتحصيل: {name}",
                "body": f"رصيد مستحق لدينا {AppFmt_num(balance)} ج.م.",
            })

    # 3) الموردون المستحق لهم علينا
    ap_rows = (
        db.query(JournalEntryLine.supplier_id, SupplierModel.name,
                 func.coalesce(func.sum(JournalEntryLine.credit) - func.sum(JournalEntryLine.debit), 0))
        .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
        .join(Account, Account.id == JournalEntryLine.account_id)
        .join(SupplierModel, SupplierModel.id == JournalEntryLine.supplier_id)
        .filter(
            JournalEntry.company_id == company_id,
            JournalEntryLine.supplier_id.isnot(None),
            Account.code == SystemAccountCode.ACCOUNTS_PAYABLE.value,
        )
        .group_by(JournalEntryLine.supplier_id, SupplierModel.name)
        .all()
    )
    for sid, name, net in ap_rows:
        balance = float(net or 0)
        if balance > 0:
            alerts.append({
                "kind": "payable", "severity": "info", "icon": "store",
                "title": f"مستحق الدفع: {name}",
                "body": f"رصيد مستحق لهم {AppFmt_num(balance)} ج.م.",
            })

    severity_order = {"error": 0, "warning": 1, "info": 2}
    alerts.sort(key=lambda a: severity_order.get(a["severity"], 3))
    return {"alerts": alerts, "count": len(alerts)}


def AppFmt_num(v: float) -> str:
    """تنسيق رقمي خفيف للتنبيهات (فواصل آلاف بدون كسور زائدة)."""
    s = f"{v:,.2f}"
    return s[:-3] if s.endswith(".00") else s


# ---------------------------------------------------------------- export PDF/Excel (Phase 6, بند 39/40)
@scoped.get("/export/{report_key}")
def export_report(company_id: int, report_key: str, fmt: str = "pdf",
                  start: Optional[date] = None, end: Optional[date] = None,
                  account_code: Optional[str] = None,
                  membership: CompanyUser = Depends(RoleChecker("export")),
                  db: Session = Depends(get_db)):
    """PDF/Excel لأي تقرير من: sales, purchases, inventory, expenses, vat,
    trial_balance, general_ledger. fmt = pdf | excel (أو xlsx)."""
    builder = EXPORTS.get(report_key)
    if builder is None:
        raise HTTPException(404, "تقرير غير معروف للتصدير.")
    fmt_key = "xlsx" if fmt.lower() in ("excel", "xlsx") else "pdf"
    try:
        spec = builder(db, company_id, start, end) if report_key != "general_ledger" \
            else builder(db, company_id, start, end, account_code)
    except ExportError as e:
        raise HTTPException(400, str(e))

    if fmt_key == "xlsx":
        body = build_xlsx(spec.title, spec.subtitle, spec.sheets)
        media = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        ext = "xlsx"
    else:
        body = build_pdf(spec.title, spec.subtitle, spec.headers, spec.rows, spec.totals)
        media = "application/pdf"
        ext = "pdf"

    ascii_name = f"{spec.file_name}-{date.today().isoformat()}.{ext}"
    # HTTP headers are latin-1: the Arabic filename must be percent-encoded
    # (RFC 5987) or Starlette can't even serialize the response.
    arabic_name = quote(f"{spec.display_name}-{date.today().isoformat()}.{ext}")
    headers = {
        "Content-Disposition": (
            f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{arabic_name}"
        ),
        "Content-Type": media,
    }
    return Response(content=body, media_type=media, headers=headers)


# ---------------------------------------------------------------- export jobs (background, بند 22-5)
_EXPORT_JOBS: dict[str, dict] = {}


def _run_export_job(job_id: str, company_id: int, report_key: str, fmt: str,
                     start, end, account_code):
    try:
        with SessionLocal() as db:
            builder = EXPORTS.get(report_key)
            if builder is None:
                raise ValueError("تقرير غير معروف للتصدير.")
            fmt_key = "xlsx" if fmt.lower() in ("excel", "xlsx") else "pdf"
            spec = builder(db, company_id, start, end) if report_key != "general_ledger" \
                else builder(db, company_id, start, end, account_code)
            if fmt_key == "xlsx":
                body = build_xlsx(spec.title, spec.subtitle, spec.sheets)
                media = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                ext = "xlsx"
            else:
                body = build_pdf(spec.title, spec.subtitle, spec.headers, spec.rows, spec.totals)
                media = "application/pdf"
                ext = "pdf"
            ascii_name = f"{spec.file_name}-{date.today().isoformat()}.{ext}"
            arabic_name = quote(f"{spec.display_name}-{date.today().isoformat()}.{ext}")
            _EXPORT_JOBS[job_id] = {
                "status": "ready", "body": body, "media": media,
                "ascii_name": ascii_name, "arabic_name": arabic_name,
            }
    except Exception as e:  # noqa: BLE001
        _EXPORT_JOBS[job_id] = {"status": "error", "error": str(e)}


@scoped.post("/export/{report_key}/job")
def start_export_job(company_id: int, report_key: str, fmt: str = "pdf",
                     start: Optional[date] = None, end: Optional[date] = None,
                     account_code: Optional[str] = None,
                     background: BackgroundTasks = None,
                     membership: CompanyUser = Depends(RoleChecker("export"))):
    """بدء تصدير في الخلفية — بيرجع job_id مع status=preparing."""
    import uuid as _uuid
    job_id = _uuid.uuid4().hex
    _EXPORT_JOBS[job_id] = {"status": "preparing"}
    if background is not None:
        background.add_task(_run_export_job, job_id, company_id, report_key,
                            fmt, start, end, account_code)
    return {"job_id": job_id, "status": "preparing"}


@scoped.get("/export/jobs/{job_id}")
def export_job_status(job_id: str):
    job = _EXPORT_JOBS.get(job_id)
    if job is None:
        raise HTTPException(404, "مهمة غير موجودة.")
    return {"job_id": job_id, "status": job.get("status", "preparing"),
            "error": job.get("error")}


@scoped.get("/export/jobs/{job_id}/download")
def export_job_download(job_id: str):
    job = _EXPORT_JOBS.get(job_id)
    if job is None or job.get("status") != "ready":
        raise HTTPException(404, "الملف غير جاهز.")
    headers = {
        "Content-Disposition": (
            f"attachment; filename=\"{job['ascii_name']}\"; "
            f"filename*=UTF-8''{job['arabic_name']}"
        ),
        "Content-Type": job["media"],
    }
    return Response(content=job["body"], media_type=job["media"], headers=headers)


# --------------------------------------------------------------------------
# إشعار / شهادة خصم ضريبة الدخل — قانون 91 لسنة 2005 (بند الضرائب الجديدة)
# --------------------------------------------------------------------------
@scoped.get("/withholding-notice/{doc_type}/{invoice_id}")
def withholding_notice(company_id: int, doc_type: str, invoice_id: int,
                       membership: CompanyUser = Depends(RoleChecker("export")),
                       db: Session = Depends(get_db)):
    """ورقة A4 PDF: لوجو الشركة + تاريخ اليوم في النص + عنوان «إشعار/شهادة خصم
    وفقاً لقانون 91 لسنة 2005»، ثم «شركة … إنه تم خصم مبلغ قدره … بالرقمان
    والحروف»، ثم اسم الشركة المخصوم منها، البطاقة الضريبية، رقم الفاتورة،
    مبلغ التعامل، نسبة الخصم، ثم اعتماد.

    doc_type = sale      → إشعار خصم نأخذه من العميل عند السداد (العميل خصم).
    doc_type = purchase  → شهادة نسلّمها للمورد بعد خصمنا الضريبة منه.
    """
    if doc_type not in ("sale", "purchase"):
        raise HTTPException(404, "نوع مستند غير معروف.")
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    if company is None:
        raise HTTPException(404, "الشركة غير موجودة.")

    if doc_type == "sale":
        inv = (db.query(SalesInvoice)
               .filter(SalesInvoice.id == invoice_id, SalesInvoice.company_id == company_id)
               .one_or_none())
        if inv is None:
            raise HTTPException(404, "الفاتورة غير موجودة.")
        if not inv.withholding_amount:
            raise HTTPException(400, "هذه الفاتورة بلا ضريبة خصم — فعّلها عند تسجيل البيع أولًا.")
        party = (db.query(Customer).filter(Customer.id == inv.customer_id).one_or_none()
                 if inv.customer_id else None)
        issuer_name = party.name if party else "العميل"
        withheld_from = company.name
        doc_kind = "sale"
        number, deal = inv.invoice_number, inv.total - inv.vat_amount
    else:
        inv = (db.query(PurchaseInvoice)
               .filter(PurchaseInvoice.id == invoice_id, PurchaseInvoice.company_id == company_id)
               .one_or_none())
        if inv is None:
            raise HTTPException(404, "الفاتورة غير موجودة.")
        if not inv.withholding_amount:
            raise HTTPException(400, "هذه الفاتورة بلا ضريبة خصم — فعّلها عند تسجيل الشراء أولًا.")
        party = (db.query(Supplier).filter(Supplier.id == inv.supplier_id).one_or_none()
                 if inv.supplier_id else None)
        issuer_name = company.name
        withheld_from = party.name if party else company.name
        doc_kind = "purchase"
        number, deal = inv.invoice_number, inv.total - inv.vat_amount

    body = build_withholding_notice(
        company_name=company.name, tax_card_no=company.tax_card_no,
        issuer_name=issuer_name, withheld_from=withheld_from,
        invoice_number=number, invoice_date=date.today(),
        deal_amount=deal, rate=inv.withholding_rate,
        kind_label=withholding_kind_label(inv.withholding_kind),
        withholding_amount=inv.withholding_amount, doc_kind=doc_kind,
    )
    kind_word = "إشعار-خصم" if doc_kind == "sale" else "شهادة-خصم"
    ascii_name = f"hesabatak-withholding-{number}-{date.today().isoformat()}.pdf"
    arabic_name = quote(f"{kind_word}-{number}-{date.today().isoformat()}.pdf")
    return Response(content=body, media_type="application/pdf", headers={
        "Content-Disposition": (
            f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{arabic_name}"
        ),
    })


# ---------------------------------------------------------------- backup / restore (Phase 6, بند 59/60)
@scoped.get("/backup")
def backup_company(
    company_id: int,
    membership: CompanyUser = Depends(RoleChecker("backup")),
    db: Session = Depends(get_db),
):
    """نسخة احتياطية كاملة للشركة في ملف JSON واحد قابل للقراءة (بند 59)."""
    body, disposition = export_backup_file(db, company_id)
    return Response(content=body, media_type="application/json",
                    headers={"Content-Disposition": disposition})


@scoped.post("/restore")
def restore_company(
    company_id: int,
    payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("backup")),
    db: Session = Depends(get_db),
):
    """استعادة نسخة احتياطية (وضع الاستبدال): يستبدل بيانات الشركة الحالية بالكامل
    بعد التحقق من توازنها محاسبيًا؛ أي خطأ يعني التراجع عن كل شيء (بند 60).
    محتوى ملف النسخة يُرسل JSON في جسم الطلب."""
    try:
        entries = restore_backup(db, company_id, payload)
    except RestoreError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception:
        db.rollback()
        raise HTTPException(400, "تعذر قراءة النسخة الاحتياطية. تأكد من اختيار ملف صحيح.")
    return {"status": "ok", "journal_entries_restored": entries,
            "message": "تمت الاستعادة بنجاح"}




# ======================================================================
# الإقرارات الضريبية + الأجور والمرتبات (0.9.8)
# ======================================================================
def _money_json(value):
    if isinstance(value, Decimal):
        return str(value)
    if isinstance(value, dict):
        return {k: _money_json(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_money_json(v) for v in value]
    return value


def _employee_payload(emp) -> dict:
    return {
        "id": emp.id, "code": emp.code, "full_name": emp.full_name,
        "nationality_code": emp.nationality_code, "national_id": emp.national_id,
        "passport_no": emp.passport_no, "new_passport_no": emp.new_passport_no,
        "phone": emp.phone, "work_permit_status": emp.work_permit_status,
        "work_permit_no": emp.work_permit_no, "job_title": emp.job_title,
        "branch_name": emp.branch_name, "tax_treatment_code": emp.tax_treatment_code,
        "original_employer_tax_reg_no": emp.original_employer_tax_reg_no,
        "insurance_status_code": emp.insurance_status_code,
        "insurance_no": emp.insurance_no,
        "insurance_override": bool(emp.insurance_override),
        "insurance_override_amount": (
            str(emp.insurance_override_amount)
            if emp.insurance_override_amount is not None else None),
        "insurance_start_date": emp.insurance_start_date.isoformat() if emp.insurance_start_date else None,
        "previous_period_instalment": str(emp.previous_period_instalment),
        "end_of_service_date": emp.end_of_service_date.isoformat() if emp.end_of_service_date else None,
        "insurance_end_date": emp.insurance_end_date.isoformat() if emp.insurance_end_date else None,
        "hire_date": emp.hire_date.isoformat() if emp.hire_date else None,
        "uhi_status": emp.uhi_status, "non_working_wives": emp.non_working_wives,
        "dependents": emp.dependents, "bank_account": emp.bank_account,
        "is_active": emp.is_active, "notes": emp.notes,
        "components": [
            {"id": c.id, "name_ar": c.name_ar, "kind": c.kind,
             "column_code": c.column_code, "amount": str(c.amount),
             "taxable": c.taxable, "insurable": c.insurable,
             "calc_kind": c.calc_kind or "fixed", "hours": str(c.hours or 0)}
            for c in sorted(emp.components, key=lambda c: (c.position, c.id or 0))
        ],
    }


def _payroll_preview_json(preview: dict) -> dict:
    out = {k: v for k, v in preview.items() if k != "rows"}
    rows = []
    for entry in preview["rows"]:
        emp, line = entry["employee"], entry["line"]
        rows.append({
            "employee_id": emp.id, "employee_name": emp.full_name,
            "employee_code": emp.code, "line_id": line.id,
            "days_worked": line.days_worked,
            "gross": str(line.gross), "insurable_wage": str(line.insurable_wage),
            "employee_si": str(line.employee_si), "employer_si": str(line.employer_si),
            "uhi_employee": str(line.uhi_employee), "uhi_employer": str(line.uhi_employer),
            "taxable": str(line.taxable), "tax": str(line.tax),
            "martyrs_fund": str(line.martyrs_fund),
            "other_deductions": str(line.other_deductions),
            "net_pay": str(line.net_pay),
            "breakdown": line.breakdown,
            "items": [
                {"name_ar": i.name_ar, "kind": i.kind, "column_code": i.column_code,
                 "amount": str(i.amount), "taxable": i.taxable, "insurable": i.insurable}
                for i in entry["items"]
            ],
        })
    out["rows"] = rows
    out["totals"] = _money_json(preview["totals"])
    return _money_json(out)


def _preview_json(preview: dict) -> dict:
    if preview["return_key"] == "payroll":
        return _payroll_preview_json(preview)
    return _money_json(preview)


def _require_payroll(membership: CompanyUser) -> None:
    """Payroll data (salaries, national IDs) is owner + accountant only."""
    if membership.role not in ("owner", "accountant"):
        raise HTTPException(403, "بيانات المرتبات متاحة للمالك والمحاسب فقط.")


@scoped.get("/tax-returns")
def tax_returns_list(
    company_id: int, period: str = Query(...),
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    """حالة الإقرارات الأربعة لشهر معيّن."""
    from app.accounting.tax_returns import returns_status, TaxReturnError
    try:
        return {"period": period, "returns": returns_status(db, company_id, period)}
    except TaxReturnError as e:
        db.rollback()
        raise HTTPException(400, str(e))


@scoped.get("/tax-returns/{return_key}/preview")
def tax_return_preview(
    company_id: int, return_key: str, period: str = Query(...),
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.accounting.tax_exports import preview_for
    if return_key == "payroll":
        _require_payroll(membership)
    try:
        preview = preview_for(db, company_id, period, return_key)
        db.commit()
        return _preview_json(preview)
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/tax-returns/{return_key}/export")
def tax_return_export(
    company_id: int, return_key: str, period: str = Query(...),
    fill_computed: bool = True,
    membership: CompanyUser = Depends(RoleChecker("export")),
    db: Session = Depends(get_db),
):
    """تصدير Excel بنموذج المصلحة — يُرفض لو فيه خطأ مانع أو الفترة مقفولة."""
    from app.accounting.tax_exports import build_return_xlsx
    if return_key == "payroll":
        _require_payroll(membership)
    try:
        file_name, content, _preview = build_return_xlsx(
            db, company_id, period, return_key, fill_computed=fill_computed)
        db.commit()
        return Response(
            content=content,
            media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            headers={"Content-Disposition": f'attachment; filename="{file_name}"'},
        )
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/tax-returns/{return_key}/submit")
def tax_return_submit(
    company_id: int, return_key: str, period: str = Query(...),
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    """«تم التقديم وقفل الفترة» — يُسجَّل مع من قام به."""
    from app.accounting.tax_returns import lock_period
    if membership.role != "owner":
        raise HTTPException(403, "قفل الفترة يحتاج صلاحية المالك.")
    if return_key == "payroll":
        _require_payroll(membership)
    try:
        lock = lock_period(db, company_id, return_key, period, membership.user_id)
        db.add(AuditLog(company_id=company_id, user_id=membership.user_id,
                        action="tax_return_submit", entity_type="tax_return_lock",
                        entity_id=lock.id, new_value=f"{return_key}:{period}"))
        db.commit()
        return {"status": "ok", "locked": True}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/tax-returns/{return_key}/unlock")
def tax_return_unlock(
    company_id: int, return_key: str, period: str = Query(...),
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    """فتح الفترة — للمالك فقط، ويسجّل في سجل التدقيق."""
    from app.accounting.tax_returns import unlock_period
    if membership.role != "owner":
        raise HTTPException(403, "فتح الفترة يحتاج صلاحية المالك.")
    try:
        unlock_period(db, company_id, return_key, period, membership.user_id)
        db.add(AuditLog(company_id=company_id, user_id=membership.user_id,
                        action="tax_return_unlock", entity_type="tax_return_lock",
                        new_value=f"{return_key}:{period}"))
        db.commit()
        return {"status": "ok", "locked": False}
    except Exception as e:
        _friendly_error(e, db)


def _tax_export_response(file_name: str, content: bytes, media_type: str) -> Response:
    return Response(
        content=content, media_type=media_type,
        headers={"Content-Disposition": f'attachment; filename="{file_name}"'},
    )


@scoped.post("/tax-returns/{return_key}/export-csv")
def tax_return_export_csv(
    company_id: int, return_key: str, period: str = Query(...),
    fill_computed: bool = True,
    membership: CompanyUser = Depends(RoleChecker("export")),
    db: Session = Depends(get_db),
):
    """تصدير CSV بترميز UTF-8 مع BOM (البند 20-4) — إكسل يفتح العربي."""
    from app.accounting.tax_exports import TaxExportError, build_return_csv
    if return_key == "payroll":
        _require_payroll(membership)
    try:
        file_name, content = build_return_csv(
            db, company_id, period, return_key, fill_computed=fill_computed)
        db.commit()
    except TaxExportError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception as e:
        _friendly_error(e, db)
    return _tax_export_response(file_name, content, "text/csv; charset=utf-8")


@scoped.post("/tax-returns/{return_key}/export-pdf")
def tax_return_export_pdf(
    company_id: int, return_key: str, period: str = Query(...),
    fill_computed: bool = True,
    membership: CompanyUser = Depends(RoleChecker("export")),
    db: Session = Depends(get_db),
):
    """نسخة PDF للطباعة من نفس صفوف الإقرار (البند 20-4)."""
    from app.accounting.tax_exports import TaxExportError, build_return_pdf
    if return_key == "payroll":
        _require_payroll(membership)
    try:
        file_name, content = build_return_pdf(
            db, company_id, period, return_key, fill_computed=fill_computed)
        db.commit()
    except TaxExportError as e:
        db.rollback()
        raise HTTPException(400, str(e))
    except Exception as e:
        _friendly_error(e, db)
    return _tax_export_response(file_name, content, "application/pdf")


@scoped.get("/tax-lookups")
def tax_lookups(
    company_id: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    """قوائم الأكواد التي تحتاجها شاشات الإقرارات."""
    from app.models.tax import (
        VatCommodityCode, WhtDeductionType, WhtTransactionNature,
    )
    from app.accounting.tax_returns import seed_lookups
    seed_lookups(db)
    company = db.query(Company).filter(Company.id == company_id).one_or_none()
    rates = company_rates(db, company_id)
    db.commit()
    return {
        # نسب الخصم والإضافة بتاعة الشركة (البند 5) — مش hard-coded في الشاشة.
        "wht_rates": [
            {"kind": r["kind"], "label_ar": r["label_ar"],
             "rate_pct": str(r["rate_pct"])}
            for r in rates.values()
        ],
        "withholding_allowed": withholding_allowed(company, "sale"),
        "withholding_allowed_sales": withholding_allowed(company, "sale"),
        "withholding_allowed_purchases": withholding_allowed(company, "purchase"),
        "withholding_blocked_reason": withholding_blocked_reason(company, "sale"),
        # سداد الموردين مش بيتوقف بنظام الشركة — الاستثناء بيبقى على المورد نفسه.
        "withholding_blocked_reason_purchases": "",
        "vat_filing_frequency": (company.vat_filing_frequency or "monthly") if company else "monthly",
        "commodity_codes": [
            {"code": c.code, "name_ar": c.name_ar, "applies_to": c.applies_to}
            for c in db.query(VatCommodityCode).filter(VatCommodityCode.is_active.is_(True))
            .order_by(VatCommodityCode.code).all()
        ],
        "wht_natures": [
            {"code": n.code, "name_ar": n.name_ar}
            for n in db.query(WhtTransactionNature).order_by(WhtTransactionNature.code).all()
        ],
        "wht_deduction_types": [
            {"code": t.code, "name_ar": t.name_ar,
             "default_rate": str(t.default_rate) if t.default_rate is not None else None}
            for t in db.query(WhtDeductionType).order_by(WhtDeductionType.code).all()
        ],
    }


@scoped.patch("/wht-deductions/{deduction_id}")
def update_wht_deduction(
    company_id: int, deduction_id: int, payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    """تعديل أكواد سطر نموذج 41 — فقط قبل تقديم الفترة."""
    from app.models.tax import WhtDeduction
    from app.accounting.tax_returns import is_locked
    row = (
        db.query(WhtDeduction)
        .filter(WhtDeduction.id == deduction_id, WhtDeduction.company_id == company_id)
        .one_or_none()
    )
    if row is None:
        raise HTTPException(404, "السطر غير موجود.")
    if is_locked(db, company_id, "wht-41", row.period):
        raise HTTPException(400, "الفترة مقفولة — التصحيح بقيد عكس.")
    for key in ("transaction_nature_code", "deduction_type_code", "tax_office_name",
                "tax_office_code", "payee_name", "payee_address"):
        if key in payload:
            setattr(row, key, payload[key] if payload[key] != "" else None)
    db.commit()
    return {"status": "ok"}


# ---------------------------------------------------------------- payroll
@scoped.get("/payroll/components/presets")
def payroll_component_presets(
    company_id: int,
    membership: CompanyUser = Depends(verify_company_access),
):
    """بنود المرتبات القياسية اللي طلبها صاحب العمل — مصدر واحد للواجهة."""
    from app.accounting.payroll_components import presets_payload
    _require_payroll(membership)
    return {"components": presets_payload()}


@scoped.get("/payroll/settings/{year}")
def payroll_settings_get(
    company_id: int, year: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.accounting.payroll import get_settings
    _require_payroll(membership)
    s = get_settings(db, company_id, year)
    db.commit()
    return {
        "year": s.year, "insurable_min": str(s.insurable_min),
        "insurable_max": str(s.insurable_max),
        "employee_si_rate": str(s.employee_si_rate),
        "employer_si_rate": str(s.employer_si_rate),
        "uhi_employee_rate": str(s.uhi_employee_rate),
        "uhi_employer_rate": str(s.uhi_employer_rate),
        "personal_exemption": str(s.personal_exemption),
        "flat_tax_rate": str(s.flat_tax_rate), "stamp_duty": str(s.stamp_duty),
        "martyrs_rate": str(s.martyrs_rate), "disability_rate": str(s.disability_rate),
        "max_days": s.max_days,
        "overtime_day_premium": str(s.overtime_day_premium),
        "overtime_night_premium": str(s.overtime_night_premium),
        "holiday_premium": str(s.holiday_premium),
        "work_days_per_month": s.work_days_per_month,
        "work_hours_per_day": s.work_hours_per_day,
        "confirmed_at": s.confirmed_at.isoformat() if s.confirmed_at else None,
        "brackets": [
            {"up_to": str(b.up_to) if b.up_to is not None else None, "rate": str(b.rate)}
            for b in sorted(s.brackets, key=lambda b: (b.position, b.id or 0))
        ],
    }


@scoped.put("/payroll/settings/{year}")
def payroll_settings_put(
    company_id: int, year: int, payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("manage_settings")),
    db: Session = Depends(get_db),
):
    """تعديل معدلات السنة — كل قيمة بمصدرها في الواجهة، والقيم غير مُفترضة."""
    from app.accounting.payroll import get_settings
    from app.models.payroll import PayrollTaxBracket
    _require_payroll(membership)
    s = get_settings(db, company_id, year)
    numeric = ("insurable_min", "insurable_max", "employee_si_rate", "employer_si_rate",
               "uhi_employee_rate", "uhi_employer_rate", "personal_exemption",
               "flat_tax_rate", "stamp_duty", "martyrs_rate", "disability_rate",
               "overtime_day_premium", "overtime_night_premium", "holiday_premium")
    for key in numeric:
        if key in payload and payload[key] not in (None, ""):
            setattr(s, key, Decimal(str(payload[key])))
    for key in ("max_days", "work_days_per_month", "work_hours_per_day"):
        if payload.get(key) not in (None, ""):
            setattr(s, key, int(payload[key]))
    if isinstance(payload.get("brackets"), list) and payload["brackets"]:
        db.query(PayrollTaxBracket).filter(PayrollTaxBracket.settings_id == s.id).delete()
        for i, b in enumerate(payload["brackets"]):
            up_to = b.get("up_to")
            db.add(PayrollTaxBracket(
                settings_id=s.id, position=i,
                up_to=Decimal(str(up_to)) if up_to not in (None, "") else None,
                rate=Decimal(str(b.get("rate") or 0)),
            ))
    if payload.get("confirm") in (True, "true", 1, "1"):
        s.confirmed_by = membership.user_id
        s.confirmed_at = date.today()
    db.commit()
    return {"status": "ok"}


@scoped.get("/employees")
def employees_list(
    company_id: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.models.payroll import Employee
    _require_payroll(membership)
    rows = (
        db.query(Employee)
        .filter(Employee.company_id == company_id)
        .order_by(Employee.full_name)
        .all()
    )
    return [_employee_payload(e) for e in rows]


@scoped.post("/employees")
def employee_create(
    company_id: int, payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.models.payroll import Employee, EmployeeSalaryComponent
    _require_payroll(membership)
    if not str(payload.get("full_name") or "").strip():
        raise HTTPException(400, "اسم الموظف مطلوب.")
    national_id = str(payload.get("national_id") or "").strip()
    nationality = str(payload.get("nationality_code") or "01")
    if nationality in ("01", "03", "05") and national_id and not (
            len(national_id) == 14 and national_id.isdigit()):
        raise HTTPException(400, "الرقم القومي لازم يكون 14 رقمًا.")
    if nationality in ("02", "04") and not str(payload.get("passport_no") or "").strip():
        raise HTTPException(400, "رقم الجواز مطلوب لغير المصريين.")
    emp = Employee(company_id=company_id, full_name=str(payload["full_name"]).strip())
    _fill_employee(emp, payload)
    db.add(emp)
    db.flush()
    _replace_components(db, emp, payload.get("components") or [])
    db.commit()
    return _employee_payload(emp)


def _fill_employee(emp, payload: dict) -> None:
    text_fields = ("code", "nationality_code", "national_id", "passport_no",
                   "new_passport_no", "phone", "work_permit_status", "work_permit_no",
                   "job_title", "branch_name", "tax_treatment_code",
                   "original_employer_tax_reg_no", "insurance_status_code",
                   "insurance_no", "uhi_status", "bank_account", "notes")
    for key in text_fields:
        if key in payload:
            value = payload[key]
            setattr(emp, key, str(value).strip() if value not in (None, "") else None)
    date_fields = ("insurance_start_date", "end_of_service_date", "insurance_end_date", "hire_date")
    for key in date_fields:
        if key in payload:
            value = payload[key]
            setattr(emp, key, date.fromisoformat(value) if value else None)
    if "previous_period_instalment" in payload and payload["previous_period_instalment"] not in (None, ""):
        emp.previous_period_instalment = Decimal(str(payload["previous_period_instalment"]))
    # Patch 23: حصة التأمينات اليدوية — لو المفتاح مقفول المبلغ بيتشال.
    if "insurance_override" in payload:
        emp.insurance_override = bool(payload["insurance_override"])
    if "insurance_override_amount" in payload:
        value = payload["insurance_override_amount"]
        emp.insurance_override_amount = (
            Decimal(str(value)) if value not in (None, "") else None)
    if emp.insurance_override and emp.insurance_override_amount is None:
        raise HTTPException(400, "اكتب مبلغ التأمينات اليدوي أو اقفل الخيار.")
    for key in ("non_working_wives", "dependents"):
        if payload.get(key) not in (None, ""):
            setattr(emp, key, int(payload[key]))
    if "is_active" in payload:
        emp.is_active = bool(payload["is_active"])


def _replace_components(db: Session, emp, components: list) -> None:
    from app.models.payroll import EmployeeSalaryComponent
    emp.components.clear()
    db.flush()
    for i, c in enumerate(components):
        if not str(c.get("name_ar") or "").strip():
            continue
        db.add(EmployeeSalaryComponent(
            employee_id=emp.id, name_ar=str(c["name_ar"]).strip(),
            kind=c.get("kind") or "earning", column_code=c.get("column_code"),
            amount=Decimal(str(c.get("amount") or 0)),
            taxable=bool(c.get("taxable", True)), insurable=bool(c.get("insurable", True)),
            position=i,
            calc_kind=(c.get("calc_kind") or "fixed"),
            hours=Decimal(str(c.get("hours") or 0)),
        ))
    db.flush()


@scoped.put("/employees/{employee_id}")
def employee_update(
    company_id: int, employee_id: int, payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.models.payroll import Employee
    _require_payroll(membership)
    emp = (
        db.query(Employee)
        .filter(Employee.id == employee_id, Employee.company_id == company_id)
        .one_or_none()
    )
    if emp is None:
        raise HTTPException(404, "الموظف غير موجود.")
    if payload.get("full_name"):
        emp.full_name = str(payload["full_name"]).strip()
    _fill_employee(emp, payload)
    if "components" in payload:
        _replace_components(db, emp, payload["components"] or [])
    db.commit()
    return _employee_payload(emp)


@scoped.delete("/employees/{employee_id}")
def employee_delete(
    company_id: int, employee_id: int,
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.models.payroll import Employee
    _require_payroll(membership)
    emp = (
        db.query(Employee)
        .filter(Employee.id == employee_id, Employee.company_id == company_id)
        .one_or_none()
    )
    if emp is None:
        raise HTTPException(404, "الموظف غير موجود.")
    emp.is_active = False
    db.commit()
    return {"status": "ok"}


@scoped.get("/payroll/runs")
def payroll_runs_list(
    company_id: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.models.payroll import PayrollRun
    _require_payroll(membership)
    rows = (
        db.query(PayrollRun)
        .filter(PayrollRun.company_id == company_id)
        .order_by(PayrollRun.period.desc())
        .all()
    )
    return [
        {"id": r.id, "period": r.period, "status": r.status,
         "gross_total": str(r.gross_total), "net_total": str(r.net_total),
         "tax_total": str(r.tax_total), "lines": len(r.lines)}
        for r in rows
    ]


@scoped.post("/payroll/runs")
def payroll_run_create(
    company_id: int, period: str = Query(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.accounting.payroll import create_run
    _require_payroll(membership)
    try:
        run = create_run(db, company_id, period)
        db.commit()
        return {"id": run.id, "period": run.period, "status": run.status}
    except Exception as e:
        _friendly_error(e, db)


@scoped.get("/payroll/runs/{run_id}")
def payroll_run_get(
    company_id: int, run_id: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.models.payroll import PayrollLine, PayrollRun
    _require_payroll(membership)
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.id == run_id, PayrollRun.company_id == company_id)
        .one_or_none()
    )
    if run is None:
        raise HTTPException(404, "الكشف غير موجود.")
    from app.models.payroll import Employee
    employees = {
        e.id: e for e in db.query(Employee).filter(Employee.company_id == company_id).all()
    }
    lines = []
    for line in sorted(run.lines, key=lambda l: l.id):
        emp = employees.get(line.employee_id)
        lines.append({
            "id": line.id, "employee_id": line.employee_id,
            "employee_name": emp.full_name if emp else "",
            "days_worked": line.days_worked,
            "insurance_manual": bool(emp.insurance_override) if emp else False,
            "insurance_manual_amount": (
                str(emp.insurance_override_amount)
                if emp is not None and emp.insurance_override
                and emp.insurance_override_amount is not None else None),
            "gross": str(line.gross), "insurable_wage": str(line.insurable_wage),
            "employee_si": str(line.employee_si), "employer_si": str(line.employer_si),
            "uhi_employee": str(line.uhi_employee), "uhi_employer": str(line.uhi_employer),
            "taxable": str(line.taxable), "tax": str(line.tax),
            "martyrs_fund": str(line.martyrs_fund),
            "other_deductions": str(line.other_deductions), "net_pay": str(line.net_pay),
            "breakdown": line.breakdown,
            "items": [
                {"name_ar": i.name_ar, "kind": i.kind, "column_code": i.column_code,
                 "amount": str(i.amount), "taxable": i.taxable, "insurable": i.insurable,
                 "calc_kind": i.calc_kind or "fixed", "hours": str(i.hours or 0)}
                for i in sorted(line.items, key=lambda i: i.id)
            ],
        })
    return {
        "id": run.id, "period": run.period, "status": run.status,
        "gross_total": str(run.gross_total), "net_total": str(run.net_total),
        "tax_total": str(run.tax_total),
        "employee_si_total": str(run.employee_si_total),
        "employer_si_total": str(run.employer_si_total),
        "journal_entry_id": run.journal_entry_id, "lines": lines,
    }


@scoped.put("/payroll/runs/{run_id}/lines/{line_id}")
def payroll_line_update(
    company_id: int, run_id: int, line_id: int, payload: dict = Body(...),
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    """تعديل أيام العمل/بنود سطر قبل الاعتماد — إعادة الحساب فورًا."""
    from app.models.payroll import PayrollLine, PayrollLineItem, PayrollRun
    from app.accounting.payroll import recalc_line
    _require_payroll(membership)
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.id == run_id, PayrollRun.company_id == company_id)
        .one_or_none()
    )
    if run is None:
        raise HTTPException(404, "الكشف غير موجود.")
    line = (
        db.query(PayrollLine)
        .filter(PayrollLine.id == line_id, PayrollLine.run_id == run.id)
        .one_or_none()
    )
    if line is None:
        raise HTTPException(404, "السطر غير موجود.")
    try:
        if payload.get("days_worked") not in (None, ""):
            line.days_worked = int(payload["days_worked"])
        if isinstance(payload.get("items"), list):
            db.query(PayrollLineItem).filter(PayrollLineItem.line_id == line.id).delete()
            for item in payload["items"]:
                db.add(PayrollLineItem(
                    line_id=line.id, name_ar=str(item.get("name_ar") or "بند"),
                    kind=item.get("kind") or "earning",
                    column_code=item.get("column_code"),
                    amount=Decimal(str(item.get("amount") or 0)),
                    taxable=bool(item.get("taxable", True)),
                    insurable=bool(item.get("insurable", True)),
                    calc_kind=(item.get("calc_kind") or "fixed"),
                    hours=Decimal(str(item.get("hours") or 0)),
                ))
            db.flush()
        db.refresh(line)
        recalc_line(db, line)
        db.commit()
        return {"status": "ok", "net_pay": str(line.net_pay)}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/payroll/runs/{run_id}/approve")
def payroll_run_approve(
    company_id: int, run_id: int,
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.models.payroll import PayrollRun
    from app.accounting.payroll import approve_run
    _require_payroll(membership)
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.id == run_id, PayrollRun.company_id == company_id)
        .one_or_none()
    )
    if run is None:
        raise HTTPException(404, "الكشف غير موجود.")
    try:
        approve_run(db, run, membership.user_id)
        db.commit()
        return {"status": run.status, "journal_entry_id": run.journal_entry_id}
    except Exception as e:
        _friendly_error(e, db)


@scoped.post("/payroll/runs/{run_id}/pay")
def payroll_run_pay(
    company_id: int, run_id: int, method: str = "bank",
    membership: CompanyUser = Depends(RoleChecker("record")),
    db: Session = Depends(get_db),
):
    from app.models.payroll import PayrollRun
    from app.accounting.payroll import pay_run
    _require_payroll(membership)
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.id == run_id, PayrollRun.company_id == company_id)
        .one_or_none()
    )
    if run is None:
        raise HTTPException(404, "الكشف غير موجود.")
    try:
        pay_run(db, run, method=method)
        db.commit()
        return {"status": run.status}
    except Exception as e:
        _friendly_error(e, db)


@scoped.get("/payroll/runs/{run_id}/payslip/{employee_id}")
def payroll_payslip(
    company_id: int, run_id: int, employee_id: int,
    membership: CompanyUser = Depends(verify_company_access),
    db: Session = Depends(get_db),
):
    from app.models.payroll import Employee, PayrollLine, PayrollRun
    _require_payroll(membership)
    run = (
        db.query(PayrollRun)
        .filter(PayrollRun.id == run_id, PayrollRun.company_id == company_id)
        .one_or_none()
    )
    if run is None:
        raise HTTPException(404, "الكشف غير موجود.")
    line = (
        db.query(PayrollLine)
        .filter(PayrollLine.run_id == run.id, PayrollLine.employee_id == employee_id)
        .one_or_none()
    )
    if line is None:
        raise HTTPException(404, "لا يوجد سطر للموظف في هذا الكشف.")
    emp = db.get(Employee, employee_id)
    return {
        "period": run.period, "status": run.status,
        "employee": _employee_payload(emp), "line": {
            "days_worked": line.days_worked, "gross": str(line.gross),
            "insurable_wage": str(line.insurable_wage),
            "employee_si": str(line.employee_si), "employer_si": str(line.employer_si),
            "uhi_employee": str(line.uhi_employee), "taxable": str(line.taxable),
            "tax": str(line.tax),
            "martyrs_fund": str(line.martyrs_fund),
            "other_deductions": str(line.other_deductions),
            "net_pay": str(line.net_pay), "breakdown": line.breakdown,
        },
        "items": [
            {"name_ar": i.name_ar, "kind": i.kind, "amount": str(i.amount)}
            for i in sorted(line.items, key=lambda i: i.id)
        ],
    }


# is_platform_admin انتقلت إلى app/auth/dependencies.py — هي نفسها المستخدمة
# في require_platform_admin لكل مسارات /admin/*.
SUPPORT_TOPIC_LABELS = support_delivery.TOPIC_LABELS
PRIVACY_POLICY_VERSION = "2026-01"

# ======================================================================
# لوحة الإدارة (Patch 6 + Patch 7) — /admin/*
# كل مسار هنا محمي بـ require_platform_admin:
#   * غير الأدمن ياخد 404 (مش 403) — ما نكشفش حتى وجود اللوحة؛
#   * تسجيل دخول حديث (≤10 دقائق) مطلوب بدل إعادة كتابة كلمة المرور؛
#   * 2FA إلزامي لو الأدمن فعّله من حسابه.
# الحقول المسموحة فقط: اسم الشركة، الإيميل، الموبايل، تاريخ التسجيل،
# آخر ظهور، الحالة، عدد المستخدمين. ممنوع تمامًا: فواتير، قيود، أرصدة،
# عملاء/موردين، أصناف، مرتبات، بيانات موظفين، أرقام قومية، بطاقات ضريبية،
# بيانات بنكية، ملفات مرفوعة أو محتوى تقارير.
# كل عرض وكل فعل يتكتب في platform_audit_logs.
# ======================================================================
admin_router = APIRouter(prefix="/admin", tags=["admin"])

ONLINE_WINDOW = timedelta(minutes=5)
ACTIVE_WINDOW = timedelta(days=7)
STOPPED_WINDOW = timedelta(days=14)
NEW_WINDOW = timedelta(hours=24)


def _aware(value):
    """قيم SQLite بترجع naive؛ PostgreSQL بترجع aware — نوحّد الاتنين UTC."""
    if value is None:
        return None
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def _admin_audit(db: Session, admin: User, action: str, endpoint: str | None = None,
                 entity_type: str | None = None, entity_id: int | None = None,
                 detail: str | None = None) -> None:
    try:
        db.add(PlatformAuditLog(
            user_id=admin.id, action=action, endpoint=endpoint,
            entity_type=entity_type, entity_id=entity_id, detail=detail,
        ))
        db.commit()
    except Exception:  # noqa: BLE001 — السجل ما يمنعش العملية نفسها
        db.rollback()


def _user_status(user: User, now: datetime | None = None) -> str:
    now = now or datetime.now(timezone.utc)
    seen = _aware(user.last_seen_at)
    created = _aware(user.created_at) or now
    if seen is not None:
        if now - seen <= ONLINE_WINDOW:
            return "أونلاين"
        if now - seen <= ACTIVE_WINDOW:
            return "نشط"
        return "متوقف"
    return "جديد" if now - created <= NEW_WINDOW else "متوقف"


def _max_users_count(db: Session, user_id: int) -> int:
    """عدد المستخدمين في شركة المستخدم — عدد مجمّع فقط، مش محتوى العمل."""
    count = 0
    memberships = db.query(CompanyUser).filter(CompanyUser.user_id == user_id).all()
    for m in memberships:
        count = max(count, db.query(CompanyUser)
                    .filter(CompanyUser.company_id == m.company_id).count())
    return count


def _admin_user_rows(db: Session) -> list[dict]:
    now = datetime.now(timezone.utc)
    rows = []
    for user in db.query(User).order_by(User.id).all():
        names = []
        for m in db.query(CompanyUser).filter(CompanyUser.user_id == user.id).all():
            company = db.get(Company, m.company_id)
            if company is not None:
                names.append(company.name)
        created = _aware(user.created_at)
        seen = _aware(user.last_seen_at)
        rows.append({
            "id": user.id,
            "company": "، ".join(names),
            "email": user.email,
            "phone": user.phone,
            "registered_at": created.isoformat() if created else None,
            "last_seen": seen.isoformat() if seen else None,
            "status": _user_status(user, now),
            "user_count": _max_users_count(db, user.id),
        })
    return rows


@admin_router.post("/session")
def create_admin_session(request: Request, payload: dict = Body(default={}),
                         token: str = Depends(oauth2_scheme),
                         current_user: User = Depends(get_current_user),
                         db: Session = Depends(get_db)):
    """كود 2FA صحيح → جلسة إدارة 15 دقيقة (X-Admin-Session).

    التطبيق بيعمل كده مرة واحدة، وبعدها كل طلبات /admin/* بتبعت الهيدر
    ده بدل ما تطلب الكود في كل طلب.
    """
    if not is_platform_admin(current_user):
        raise HTTPException(404, "الصفحة غير موجودة.")
    if not current_user.totp_enabled:
        raise admin_denied(
            403, "admin_2fa_setup_required",
            "فعّل المصادقة الثنائية الأول من «حسابي ← الأمان ← المصادقة الثنائية»، "
            "وبعدها افتح لوحة الإدارة.",
        )
    code = str((payload or {}).get("code") or "").strip()
    if not code:
        code = request.headers.get("x-totp-code", "")
    # Patch 13: كود TOTP أو كود استرداد لمرة واحدة — بنفس المسار.
    kind = second_factor.check(db, current_user, code)
    if kind is None:
        raise admin_denied(401, "admin_2fa_code_required",
                           "كود المصادقة الثنائية (2FA) أو كود الاسترداد مطلوب أو غير صحيح.")
    session_token = create_admin_session_token(
        user_id=current_user.id, access_token=token)
    _admin_audit(db, current_user, "admin_session", "/admin/session")
    if kind == "recovery":
        _admin_audit(db, current_user, "recovery_code_used", "/admin/session")
    return {"admin_session": session_token,
            "expires_in": ADMIN_SESSION_MINUTES * 60}


@admin_router.get("/diagnostics")
def admin_diagnostics(admin: User = Depends(require_platform_admin),
                      db: Session = Depends(get_db)):
    """تشخيص إعدادات الخدمة — كان في /health العام (Patch 13).

    أسماء المتغيرات وحالتها فقط، مفيش أي قيمة سرية. خلف بوابة الأدمن
    (2FA + جلسة/دخول حديث) عشان وجودها نفسه ما يكونش معلومة للمهاجم.
    """
    _admin_audit(db, admin, "view_diagnostics", "/admin/diagnostics")
    return {
        "status": "ok",
        "email": support_delivery.email_configured(),
        "email_channel": "brevo-api" if support_delivery._env("BREVO_API_KEY")
        else ("smtp" if support_delivery.email_configured() else "none"),
        "whatsapp": support_delivery.whatsapp_configured(),
        "platform_admin_configured": bool(
            os.environ.get("PLATFORM_ADMIN_EMAILS", "").strip()),
    }


@admin_router.get("/users")
def admin_users(admin: User = Depends(require_platform_admin),
                db: Session = Depends(get_db)):
    _admin_audit(db, admin, "view_users", "/admin/users", "user")
    return _admin_user_rows(db)


@admin_router.get("/users.csv")
def admin_users_csv(admin: User = Depends(require_platform_admin),
                    db: Session = Depends(get_db)):
    """تصدير الحقول المسموحة فقط (CSV) — مفيش أي بيانات عمل."""
    import csv
    import io
    _admin_audit(db, admin, "export_users", "/admin/users.csv", "user")
    buffer = io.StringIO()
    writer = csv.writer(buffer)
    writer.writerow(["الشركة", "الإيميل", "الموبايل", "تاريخ التسجيل",
                     "آخر ظهور", "الحالة", "عدد المستخدمين"])
    for row in _admin_user_rows(db):
        writer.writerow([row["company"], row["email"], row["phone"],
                         row["registered_at"], row["last_seen"],
                         row["status"], row["user_count"]])
    return Response(
        content=buffer.getvalue(),
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="users.csv"'},
    )


@admin_router.get("/stats")
def admin_stats(admin: User = Depends(require_platform_admin),
                db: Session = Depends(get_db)):
    """إحصائيات مجمّعة فقط — مفيش أي محتوى فواتير أو أرصدة."""
    from sqlalchemy import and_, or_
    _admin_audit(db, admin, "view_stats", "/admin/stats")
    now = datetime.now(timezone.utc)

    def _regs_since(since):
        return db.query(User).filter(User.created_at >= since).count()

    registrations = {
        "today": _regs_since(now - timedelta(days=1)),
        "week": _regs_since(now - timedelta(days=7)),
        "month": _regs_since(now - timedelta(days=30)),
    }
    online_now = db.query(User).filter(User.last_seen_at >= now - ONLINE_WINDOW).count()
    active_7d = db.query(User).filter(User.last_seen_at >= now - ACTIVE_WINDOW).count()
    stopped = db.query(User).filter(or_(
        and_(User.last_seen_at.is_(None), User.created_at < now - STOPPED_WINDOW),
        and_(User.last_seen_at.is_not(None), User.last_seen_at < now - STOPPED_WINDOW),
    )).count()
    new_users = db.query(User).filter(
        User.created_at >= now - NEW_WINDOW, User.last_seen_at.is_(None)
    ).count()

    companies_without_documents = 0
    for company in db.query(Company).all():
        has_doc = (
            db.query(SalesInvoice.id).filter(SalesInvoice.company_id == company.id).first()
            or db.query(PurchaseInvoice.id).filter(PurchaseInvoice.company_id == company.id).first()
        )
        if not has_doc:
            companies_without_documents += 1

    platform_split = {"android": 0, "ios": 0, "web": 0, "unknown": 0}
    app_versions: dict[str, int] = {}
    from app.models.company import SupportMessage
    for row in db.query(SupportMessage).all():
        key = (row.platform or "").strip().lower()
        if "android" in key:
            platform_split["android"] += 1
        elif "ios" in key or "iphone" in key:
            platform_split["ios"] += 1
        elif "web" in key:
            platform_split["web"] += 1
        else:
            platform_split["unknown"] += 1
        version = (row.app_version or "").strip()
        if version:
            app_versions[version] = app_versions.get(version, 0) + 1

    # الاحتفاظ أسبوعيًا: نسبة من سجّلوا في الأسبوع اللي رجعوا بعد 7 أيام.
    from collections import defaultdict
    weeks: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    for user in db.query(User).all():
        created = _aware(user.created_at)
        if created is None or created < now - timedelta(weeks=6):
            continue
        week_key = created.strftime("%G-W%V")
        weeks[week_key][0] += 1
        seen = _aware(user.last_seen_at)
        if seen is not None and seen >= created + timedelta(days=7):
            weeks[week_key][1] += 1
    retention = [
        {"week": week, "users": total,
         "retained": retained,
         "rate": round(retained / total, 3) if total else 0.0}
        for week, (total, retained) in sorted(weeks.items())
    ]

    return {
        "total_users": db.query(User).count(),
        "total_companies": db.query(Company).count(),
        "registrations": registrations,
        "online_now": online_now,
        "active_7d": active_7d,
        "stopped": stopped,
        "new_users": new_users,
        "companies_without_documents": companies_without_documents,
        "platform_split": platform_split,
        "app_versions": [{"version": v, "count": c}
                         for v, c in sorted(app_versions.items(),
                                            key=lambda i: i[1], reverse=True)],
        "retention_weeks": retention,
    }


@admin_router.post("/users/{user_id}/deactivate")
def admin_deactivate_user(user_id: int, admin: User = Depends(require_platform_admin),
                          db: Session = Depends(get_db)):
    target = db.get(User, user_id)
    if target is None or target.id == admin.id:
        raise HTTPException(404, "المستخدم غير موجود.")
    target.is_active = False
    _revoke_refresh_tokens(db, target.id)
    db.commit()
    _admin_audit(db, admin, "deactivate_user", f"/admin/users/{user_id}",
                 "user", target.id)
    return {"id": target.id, "is_active": False}


@admin_router.post("/users/{user_id}/activate")
def admin_activate_user(user_id: int, admin: User = Depends(require_platform_admin),
                        db: Session = Depends(get_db)):
    target = db.get(User, user_id)
    if target is None:
        raise HTTPException(404, "المستخدم غير موجود.")
    target.is_active = True
    db.commit()
    _admin_audit(db, admin, "activate_user", f"/admin/users/{user_id}",
                 "user", target.id)
    return {"id": target.id, "is_active": True}


# ------------------------------------------------- Patch 11: حذف حساب بطريقة آمنة
# «حذف» بقى افتراضيًا = تعطيل + حذف مؤقت 30 يوم (deleted_at). الحذف النهائي
# ليه مسار منفصل بتأكيد كتابي، وبيمسح بيانات الشركة اللي المستخدم مالكها
# الوحيد في نفس المعاملة.
_DELETION_RETENTION_DAYS = 30


def _admin_soft_delete_user(user_id: int, admin: User, db: Session) -> dict:
    target = db.get(User, user_id)
    if target is None or target.id == admin.id:
        raise HTTPException(404, "المستخدم غير موجود.")
    if is_platform_admin(target):
        raise HTTPException(400, "حساب أدمن المنصة ما يتمسحش من هنا.")
    now = datetime.now(timezone.utc)
    target.is_active = False
    target.deleted_at = target.deleted_at or now
    _revoke_refresh_tokens(db, target.id, now=now)
    db.commit()
    _admin_audit(db, admin, "delete_user", f"/admin/users/{user_id}",
                 "user", target.id, detail="soft_delete")
    return {"id": target.id, "deactivated": True, "deleted_at": now.isoformat(),
            "purge_after": (now + timedelta(days=_DELETION_RETENTION_DAYS)).isoformat(),
            "note": "الحساب اتعطّل، والبيانات بتتمسح نهائيًا بعد 30 يوم."}


@admin_router.delete("/users/{user_id}")
def admin_delete_user(user_id: int, admin: User = Depends(require_platform_admin),
                      db: Session = Depends(get_db)):
    return _admin_soft_delete_user(user_id, admin, db)


@admin_router.post("/users/{user_id}/delete")
def admin_delete_user_post(user_id: int, admin: User = Depends(require_platform_admin),
                          db: Session = Depends(get_db)):
    return _admin_soft_delete_user(user_id, admin, db)


def _purge_preview(db: Session, target: User) -> dict:
    from app.maintenance import sole_owner_companies
    companies = sole_owner_companies(db, target.id)
    return {
        "id": target.id,
        "email": target.email,
        "companies": [{"id": c.id, "name": c.name} for c in companies],
        "note": ("حذف الشركات دي معناه حذف كل بياناتها المحاسبية. "
                 "نزّل نسخة احتياطية للمستخدم قبل التأكيد لو محتاجها."
                 if companies else "المستخدم مش مالك وحيد لأي شركة — بيانات الشركات هتفضل."),
    }


@admin_router.get("/users/{user_id}/delete-preview")
def admin_delete_preview(user_id: int, admin: User = Depends(require_platform_admin),
                         db: Session = Depends(get_db)):
    target = db.get(User, user_id)
    if target is None:
        raise HTTPException(404, "المستخدم غير موجود.")
    return _purge_preview(db, target)


@admin_router.post("/users/{user_id}/purge")
def admin_purge_user(user_id: int, payload: dict = Body(default={}),
                     admin: User = Depends(require_platform_admin),
                     db: Session = Depends(get_db)):
    """حذف نهائي: تأكيد كتابي بالإيميل + أسماء شركات المستخدم المالك الوحيد لها."""
    from app.maintenance import purge_user, sole_owner_companies
    target = db.get(User, user_id)
    if target is None or target.id == admin.id:
        raise HTTPException(404, "المستخدم غير موجود.")
    if is_platform_admin(target):
        raise HTTPException(400, "حساب أدمن المنصة ما يتمسحش من هنا.")
    confirm_email = str((payload or {}).get("confirm_email") or "").strip().lower()
    if not confirm_email or confirm_email != (target.email or "").lower():
        raise HTTPException(400, "اكتب إيميل المستخدم كاملًا للتأكيد.")
    expected = [c.name.strip() for c in sole_owner_companies(db, target.id)]
    given = [str(name).strip() for name in ((payload or {}).get("company_names") or [])]
    if expected and given != expected:
        raise HTTPException(400, detail={
            "code": "company_confirmation_required",
            "message": ("لحذف الحساب لازم تكتب أسماء الشركات اللي هو مالكها "
                        "الوحيد بالظبط (أو تنزّل نسخة احتياطية قبلها)."),
            "companies": expected,
        })
    uid = target.id
    counts = purge_user(db, target)
    db.commit()
    _admin_audit(db, admin, "purge_user", f"/admin/users/{user_id}",
                 "user", uid,
                 detail=f"companies={counts['companies']} rows={counts['rows']}")
    return {"id": uid, "purged": True, **counts}


@admin_router.get("/support/messages")
def admin_support_messages(status: Optional[str] = Query(None),
                           admin: User = Depends(require_platform_admin),
                           db: Session = Depends(get_db)):
    """صندوق «رسائل التواصل» — تفاصيل رسائل المستخدمين للمالك فقط."""
    from app.models.company import SupportMessage
    query = db.query(SupportMessage)
    if status in ("new", "replied", "closed"):
        query = query.filter(SupportMessage.status == status)
    rows = query.order_by(SupportMessage.id.desc()).limit(200).all()
    result = []
    for row in rows:
        user = db.get(User, row.user_id)
        company = db.get(Company, row.company_id)
        result.append({
            "id": row.id,
            "created_at": _aware(row.created_at).isoformat() if row.created_at else None,
            "user_id": row.user_id,
            "user_name": getattr(user, "full_name", None),
            "company": getattr(company, "name", None),
            "topic": row.topic,
            "topic_label": SUPPORT_TOPIC_LABELS.get(row.topic, row.topic),
            "message": row.message,
            "reply_channel": row.reply_channel,
            "reply_contact": row.reply_contact,
            "status": row.status,
            "delivery_status": row.delivery_status,
            "app_version": row.app_version,
            "platform": row.platform,
        })
    _admin_audit(db, admin, "view_support_messages", "/admin/support/messages")
    return result


@admin_router.get("/support/unread-count")
def admin_support_unread(admin: User = Depends(require_platform_admin),
                         db: Session = Depends(get_db)):
    from app.models.company import SupportMessage
    count = db.query(SupportMessage).filter(SupportMessage.status == "new").count()
    _admin_audit(db, admin, "view_support_unread", "/admin/support/unread-count")
    return {"unread": count}


@admin_router.post("/support/messages/{message_id}/status")
def admin_support_set_status(message_id: int, status: str = "replied",
                            admin: User = Depends(require_platform_admin),
                            db: Session = Depends(get_db)):
    from app.models.company import SupportMessage
    if status not in ("new", "replied", "closed"):
        raise HTTPException(400, "الحالة غير صالحة.")
    row = db.get(SupportMessage, message_id)
    if row is None:
        raise HTTPException(404, "الرسالة غير موجودة.")
    row.status = status
    db.commit()
    _admin_audit(db, admin, f"support_status_{status}",
                 f"/admin/support/messages/{message_id}/status",
                 "support_message", row.id)
    return {"id": row.id, "status": row.status}


@admin_router.post("/support/messages/{message_id}/retry")
def admin_support_retry(message_id: int,
                        admin: User = Depends(require_platform_admin),
                        db: Session = Depends(get_db),
                        background: BackgroundTasks = None):
    """إعادة محاولة تسليم رسالة فشلت — نفس مهمة الخلفية."""
    from app.models.company import SupportMessage
    row = db.get(SupportMessage, message_id)
    if row is None:
        raise HTTPException(404, "الرسالة غير موجودة.")
    _admin_audit(db, admin, "support_retry",
                 f"/admin/support/messages/{message_id}/retry",
                 "support_message", row.id)
    if background is not None:
        background.add_task(support_delivery.deliver_in_new_session, row.id)
    return {"id": row.id, "delivery_status": row.delivery_status}

app.include_router(auth_router)
app.include_router(companies_router)
app.include_router(admin_router)
app.include_router(scoped)


# ---------------------------------------------------------------- PWA hosting
# خدمة واجهة الويب من نفس السيرفر (اختياري): لما HESABATAK_WEB_DIR يشاور على
# مجلد build/web، التطبيق والـ API يبقوا على نفس النطاق — تثبيت PWA سليم،
# بدون CORS، ونطاق واحد (darayby.work.gd مثلًا) على أي استضافة مجانية.
# لو المتغير مش مضبوط، السيرفر يفضل API فقط زي الأول.
#
# استثناء: لو فيه نسخة ويب متضمّنة في الكود (backend/app/static/web)، بنقدّمها
# تلقائيًا. ده بيخلّي التطبيق متاح على نفس رابط الـ API بدون أي إعداد إضافي
# وبدون خدمة استضافة تانية. المتغير لسه بيتقدّم على الافتراضي ده.
_DEFAULT_WEB_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static", "web")
_WEB_DIR = os.environ.get("HESABATAK_WEB_DIR", "").strip() or _DEFAULT_WEB_DIR
if _WEB_DIR and os.path.isdir(_WEB_DIR):
    from fastapi.staticfiles import StaticFiles

    class _NoCacheShellFiles(StaticFiles):
        """ملفات الواجهة الأساسية تتحقق من السيرفر كل مرة (no-cache).

        من غير الترويسة دي، المتصفح — وكذلك التطبيق المثبَّت على الموبايل —
        بيفضل يفتح نسخة قديمة من index.html/main.dart.js بعد كل تحديث.
        """

        async def get_response(self, path, scope):
            response = await super().get_response(path, scope)
            url_path = scope.get("path", "")
            if url_path in ("", "/", "/index.html") or url_path.endswith(
                (".js", ".json", ".html", ".webmanifest")
            ):
                response.headers["Cache-Control"] = "no-cache"
            return response

    # المُثبَّت آخر شيء بعد كل المسارات: /auth و/companies و/health تفضل شغالة،
    # والباقي بيتقدّم من ملفات Flutter المبنية.
    app.mount("/", _NoCacheShellFiles(directory=_WEB_DIR, html=True), name="web")
    print(f"[startup] serving web UI from {_WEB_DIR}")
# redeploy trigger 1796322596
