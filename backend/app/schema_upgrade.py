"""
Startup column migration (no alembic in this project).

`Base.metadata.create_all()` only creates MISSING TABLES — it never adds a
column to an existing table. That is fine for a fresh database, but the
production PostgreSQL database (Neon) already has `companies`,
`sales_invoices`, `purchase_invoices` … so every column introduced in a new
release would be invisible there and every INSERT/SELECT would fail.

This module bridges that gap: at startup, right after create_all, it inspects
`information_schema` (via SQLAlchemy's inspector) and issues the minimal
`ALTER TABLE … ADD COLUMN` statements for columns that do not exist yet.

Safety rules:
  * only ADD COLUMN — never DROP, never touches data;
  * the one deliberate exception is widening a registered encrypted column to
    TEXT (`_widen_encrypted_columns`): ciphertext cannot live in NUMERIC and
    may exceed a VARCHAR limit, and this must happen before the first write;
  * every new column carries a constant DEFAULT and NOT NULL (Postgres 11+
    stores such defaults in the catalog only, so it is O(1) on a big table);
  * it is idempotent — a second run finds every column present and does
    nothing, which matters because startup runs on every deploy;
  * a table that does not exist yet is skipped (create_all will build it with
    the full model, columns included).
"""
from __future__ import annotations

import time

from sqlalchemy import inspect, text
from sqlalchemy.engine import Engine
from sqlalchemy.exc import OperationalError

from app.models.base import schema_engine, IS_POSTGRES

# table -> [(column, sql type, default literal or None for a nullable column)]
NEW_COLUMNS: dict[str, list[tuple[str, str, str | None]]] = {
    "users": [
        # login by e-mail (0.7.x) — older cloud rows were created before it.
        ("email", "VARCHAR(150)", None),
        # Patch 7: التحقق من الإيميل/الموبايل + كود التحقق + الموافقة على
        # سياسة الخصوصية + آخر ظهور + 2FA. صفوف قديمة تبقى verified=false.
        ("email_verified", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("phone_verified", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("verification_code", "VARCHAR(6)", None),
        ("verification_code_expires", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        ("verification_attempts", "INTEGER", "0"),
        ("last_seen_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        ("privacy_accepted_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        ("privacy_policy_version", "VARCHAR(20)", None),
        ("totp_secret", "VARCHAR(64)", None),
        ("totp_enabled", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        # Patch 8: أوقات توثيق/تغيير الإيميل — كانت في الموديل بس مش هنا،
        # فكانت كل استعلامات users بتفشل على Postgres الإنتاجي.
        ("email_verified_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        ("email_changed_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        # Patch 10: إلغاء أي توكن أقدم من تغيير كلمة المرور/تسجيل الخروج من الكل.
        ("password_changed_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
        ("sessions_revoked_at", "TIMESTAMP WITH TIME ZONE" if IS_POSTGRES else "DATETIME", None),
    ],
    # Patch 6: جدول رسائل «تواصل معنا» + أعمدة تسليم/حالة أُضيفت بعد أول نشر.
    "support_messages": [
        ("reply_contact", "VARCHAR(150)", None),
        ("status", "VARCHAR(20)", "'new'"),
        ("delivery_status", "VARCHAR(20)", "'pending'"),
        ("delivery_attempts", "INTEGER", "0"),
        ("delivery_error", "VARCHAR(255)", None),
        ("app_version", "VARCHAR(50)", None),
        ("platform", "VARCHAR(50)", None),
    ],
    "companies": [
        ("catalog_mode", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("tax_card_no", "VARCHAR(50)", None),
        ("withholding_enabled", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        # إقرار ض.ق.م ربع سنوي (البند 4) — الافتراضي شهري.
        ("vat_filing_frequency", "VARCHAR(10)", "'monthly'"),
        # تعديلات قانون الضريبة على الدخل 2025 + نموذج 8 تيسيرات + نظام الدفعات.
        ("income_tax_amendments_2025", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("facilitation_form8_obtained", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("facilitation_form8_no", "VARCHAR(50)", None),
        ("facilitation_form8_date", "DATE", None),
        ("advance_payments_regime", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
    ],
    # وصف الصنف الحر (أُضيف للنموذج بعد أول نشر ولم يُضف لهذا الملحق، فظل
    # عمودًا مفقودًا في Postgres الإنتاجي: كل SELECT/INSERT على products كان
    # يفشل ويرجع 500 عند حفظ فاتورة بصنف جديد مكتوب يدويًا.
    "products": [
        ("description", "TEXT", None),
    ],
    # Patch 23: تعويض يدوي لحصة العامل في التأمينات + بنود الساعات في هيكل
    # الأجر وكشف المرتبات + علاوات قانون العمل 14/2025 وأساس أجر الساعة.
    "employees": [
        ("insurance_override", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        # مشفّر: يوسّع لـTEXT في _widen_encrypted_columns.
        ("insurance_override_amount", "TEXT", None),
    ],
    "employee_salary_components": [
        ("calc_kind", "VARCHAR(12)", "'fixed'"),
        ("hours", "NUMERIC(6,2)", "0"),
    ],
    "payroll_line_items": [
        ("calc_kind", "VARCHAR(12)", "'fixed'"),
        ("hours", "NUMERIC(6,2)", "0"),
    ],
    "payroll_settings": [
        ("overtime_day_premium", "NUMERIC(6,3)", "35"),
        ("overtime_night_premium", "NUMERIC(6,3)", "70"),
        ("holiday_premium", "NUMERIC(6,3)", "200"),
        ("work_days_per_month", "INTEGER", "30"),
        ("work_hours_per_day", "INTEGER", "8"),
    ],
    "sales_invoices": [
        ("withholding_kind", "VARCHAR(20)", None),
        ("withholding_rate", "NUMERIC(5,2)", "0"),
        ("withholding_amount", "NUMERIC(18,2)", "0"),
        # بيانات الإقرار الضريبي (0.9.8) — الافتراضات تُبقي الفواتير القديمة صالحة.
        ("tax_doc_type", "INTEGER", "1"),
        ("tax_type", "INTEGER", "1"),
        ("schedule_type", "INTEGER", "0"),
        ("statement_type", "INTEGER", "3"),
        # مرجع الدفع بالبنك (رقم الشيك/التحويل) — عمود نصي اختياري.
        ("reference", "VARCHAR(50)", None),
        # «إلغاء الفاتورة»: الإشعار الدائن الجديد مربوط بالأصل + سبب الإلغاء.
        ("reverses_document_id", "INTEGER", None),
        ("cancel_reason", "TEXT", None),
        # رقم الفاتورة الإلكترونية (internalId) + uuid المصلحة كمرجع خارجي.
        # nullable: الفواتير القديمة تفضل بلا رقم إلكتروني لحد ما المستخدم يكتبه.
        ("e_invoice_number", "VARCHAR(50)", None),
        ("eta_uuid", "VARCHAR(64)", None),
    ],
    "sales_invoice_items": [
        ("product_code", "VARCHAR(50)", None),
        ("unit_of_measure", "VARCHAR(30)", None),
        ("tax_rate", "NUMERIC(5,2)", "14"),
        ("commodity_type_code", "VARCHAR(10)", None),
        ("statement_type", "INTEGER", None),
    ],
    "purchase_invoice_items": [
        ("product_code", "VARCHAR(50)", None),
        ("unit_of_measure", "VARCHAR(30)", None),
        ("tax_rate", "NUMERIC(5,2)", "14"),
        ("commodity_type_code", "VARCHAR(10)", None),
        ("statement_type", "INTEGER", None),
        ("discount_amount", "NUMERIC(18,2)", "0"),
    ],
    # بيانات إضافية للطرفين (0.9.4): العنوان/البلد/الرقم الضريبي/ملاحظات.
    # nullable وبلا DEFAULT — صفوف قديمة تبقى فاضية، والنموذج يسمح بها اختياريًا.
    "customers": [
        ("address", "VARCHAR(255)", None),
        ("country", "VARCHAR(80)", None),
        ("tax_id", "VARCHAR(50)", None),
        ("notes", "TEXT", None),
        ("tax_reg_no", "VARCHAR(20)", None),
        ("tax_file_no", "VARCHAR(30)", None),
        ("national_id_or_passport", "VARCHAR(30)", None),
        ("is_foreign", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("payment_term_days", "INTEGER", None),
        ("party_type", "VARCHAR(10)", "'company'"),
        ("withholding_deducted", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
    ],
    "suppliers": [
        ("address", "VARCHAR(255)", None),
        ("country", "VARCHAR(80)", None),
        ("tax_id", "VARCHAR(50)", None),
        ("notes", "TEXT", None),
        ("tax_reg_no", "VARCHAR(20)", None),
        ("tax_file_no", "VARCHAR(30)", None),
        ("national_id_or_passport", "VARCHAR(30)", None),
        ("is_foreign", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("payment_term_days", "INTEGER", None),
        ("party_type", "VARCHAR(10)", "'company'"),
        ("withholding_deducted", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("bank_details", "VARCHAR(255)", None),
        ("activity", "VARCHAR(150)", None),
        # نوع المورد (0.9.9): registered | no_invoice — القديم يبقى مسجلًا.
        ("supplier_kind", "VARCHAR(20)", "'registered'"),
        # البند 15.3: استثناءات المورد من الخصم والإضافة.
        ("applies_advance_payments", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("has_form8", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
    ],
    # Patch 16: سجل أصول متعدد بالفئات والعمر ومجمع الإهلاك.
    "fixed_assets": [
        ("category", "VARCHAR(40)", "'FA_MACHINERY'"),
        ("useful_life_years", "INTEGER", None),
        ("salvage_value", "NUMERIC(18,2)", "0"),
        ("accumulated_depreciation", "NUMERIC(18,2)", "0"),
        ("is_opening", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
    ],
    # الفاتورة اللي السند بيسددها — لمنع إلغاء فاتورة عليها سند قبض/دفع.
    "payments": [
        ("applied_invoice_id", "INTEGER", None),
    ],
    "wht_deductions": [
        ("source_kind", "VARCHAR(20)", "'purchase'"),
    ],
    # لقطة tax_deductible وقت الترحيل — تبقى التقارير ثابتة لو الحساب اتغير بعدها.
    "journal_entry_lines": [
        ("tax_deductible", "BOOLEAN", None),
    ],
    "bank_accounts": [
        ("iban", "VARCHAR(50)", None),
        ("branch", "VARCHAR(120)", None),
    ],
    # شجرة الحسابات ERP (0.9.7): أعمدة بنية الشجرة والدور والرقابة الضريبية.
    # القيم الافتراضية تُبقي الحسابات القديمة كما هي (ورقة قابلة للترحيل يدويًا).
    "accounts": [
        ("level", "INTEGER", None),
        ("normal_balance", "VARCHAR(1)", None),
        ("is_contra", "BOOLEAN", "FALSE" if IS_POSTGRES else "0"),
        ("statement", "VARCHAR(2)", None),
        ("is_postable", "BOOLEAN", "TRUE" if IS_POSTGRES else "1"),
        ("subledger", "VARCHAR(20)", "'NONE'"),
        ("allow_manual_posting", "BOOLEAN", "TRUE" if IS_POSTGRES else "1"),
        ("system_role", "VARCHAR(40)", None),
        ("tax_deductible", "VARCHAR(1)", None),
    ],
    "purchase_invoices": [
        ("withholding_kind", "VARCHAR(20)", None),
        ("withholding_rate", "NUMERIC(5,2)", "0"),
        ("withholding_amount", "NUMERIC(18,2)", "0"),
        # رقم فاتورة المورد الأصلية (0.7.13) — عمود نصي اختياري بلا DEFAULT.
        ("supplier_invoice_no", "VARCHAR(50)", None),
        ("tax_doc_type", "INTEGER", "1"),
        ("tax_type", "INTEGER", "1"),
        ("schedule_type", "INTEGER", "0"),
        ("statement_type", "INTEGER", "1"),
        ("destination", "VARCHAR(20)", "'inventory'"),
        ("wht_nature_code", "INTEGER", None),
        ("wht_deduction_type_code", "INTEGER", None),
        # مرجع الدفع بالبنك (رقم الشيك/التحويل) — عمود نصي اختياري.
        ("reference", "VARCHAR(50)", None),
        # «تطبيق ض.ق.م؟» (البند 1) — الافتراضي: نعم زي السلوك الحالي.
        ("vat_applied", "BOOLEAN", "TRUE" if IS_POSTGRES else "1"),
        # «إلغاء الفاتورة»: الإشعار المدين الجديد مربوط بالأصل + سبب الإلغاء.
        ("reverses_document_id", "INTEGER", None),
        ("cancel_reason", "TEXT", None),
    ],
}


# Patch 12 (Phase A): every table the app mirrors locally carries a per-company
# change sequence for cursor-based delta sync. Curated here (instead of leaving
# it to the safety net) because a NOT NULL-able BIGINT with no default is
# exactly the O(1) case Postgres adds without rewriting the table.
for _sync_table in (
    "companies", "app_settings", "accounts", "customers", "suppliers",
    "products", "sales_invoices", "purchase_invoices", "payments", "expenses",
    "expense_categories", "bank_accounts", "fixed_assets", "financial_years",
    "cash_transactions", "bank_transactions", "tax_period_locks", "wht_rates",
    "wht_deductions", "employees", "payroll_settings", "payroll_runs",
    "tax_return_exports",
):
    NEW_COLUMNS.setdefault(_sync_table, []).append(("change_seq", "BIGINT", None))


_PRODUCT_DESCRIPTION: bool | None = None  # True once the column is known
_PRODUCT_DESCRIPTION_WARNED = False


def product_description_available(bind: Engine | None = None) -> bool:
    """Does `products.description` exist in the database right now?

    The column could not be added to the production Neon database (the ALTER
    waits for a table lock and the connection is dropped), so the app must keep
    working without it: catalog reads skip the column and new products are
    saved without it instead of failing the whole request with HTTP 500.
    """
    global _PRODUCT_DESCRIPTION, _PRODUCT_DESCRIPTION_WARNED
    if _PRODUCT_DESCRIPTION:
        return True  # موجود — مش محتاجين نعيد الفحص
    from app.models.base import engine as main_engine
    try:
        inspector = inspect(bind or main_engine)
        present = inspector.has_table("products") and any(
            c["name"] == "description" for c in inspector.get_columns("products")
        )
    except Exception as e:  # noqa: BLE001 - a transient failure must not block writes
        print(f"[startup] could not check products.description: {e!r}", flush=True)
        return True
    # ما بنخزّنش النتيجة السلبية: أول ما العمود يتضاف (محاولة تالية) القراءة
    # ترجع True تلقائيًا بدل ما تفضل محبوسة على False في العملية دي.
    if present:
        _PRODUCT_DESCRIPTION = True
    elif not _PRODUCT_DESCRIPTION_WARNED:
        _PRODUCT_DESCRIPTION_WARNED = True
        print(
            "[startup] products.description is still missing — products are "
            "saved without a description until the column can be added",
            flush=True,
        )
    return present


def diagnose_ddl_blockers(ddl: str) -> None:
    """Explain a DDL that timed out: who holds `products`, and is there an
    abandoned prepared transaction (pg_prepared_xacts), which holds locks but
    does NOT appear in pg_stat_activity."""
    from app.models.base import engine as main_engine
    try:
        with main_engine.connect() as conn:
            holders = conn.execute(text(
                "SELECT l.pid, l.mode, l.granted, a.state, "
                "a.wait_event_type, a.wait_event, "
                "round(extract(epoch from (now() - a.xact_start))) AS age_s, "
                "left(coalesce(a.query, ''), 80) "
                "FROM pg_locks l LEFT JOIN pg_stat_activity a ON a.pid = l.pid "
                "WHERE l.relation = 'products'::regclass"
            )).fetchall()
            prepared = conn.execute(text(
                "SELECT gid, prepared, owner, database FROM pg_prepared_xacts"
            )).fetchall()
        print(f"[startup] DDL blocked: {ddl}", flush=True)
        for row in holders:
            print(f"[startup] products lock: {row}", flush=True)
        if not holders:
            print("[startup] products lock: nobody holds or waits for it", flush=True)
        for row in prepared:
            print(f"[startup] prepared xact: {row}", flush=True)
        if not prepared:
            print("[startup] prepared xact: none", flush=True)
    except Exception as e:  # noqa: BLE001
        print(f"[startup] blocker diagnosis failed: {e!r}", flush=True)


def _is_transient_schema_error(exc: Exception) -> bool:
    """A connection drop / SSL reset / timeout is transient and worth retrying;
    a real SQL error (syntax, permission, lock) is not."""
    msg = str(exc).lower()
    needles = (
        "ssl connection", "connection", "server closed", "timeout",
        "connection reset", "broken pipe", "could not connect",
        "connection refused", "network", "terminat", "lock timeout",
    )
    return any(n in msg for n in needles)


def pg_error_detail(exc: Exception) -> str:
    """SQLSTATE / primary message of a psycopg2 error — the part repr() hides."""
    orig = getattr(exc, "orig", None)
    if orig is None:
        return ""
    parts: list[str] = []
    code = getattr(orig, "pgcode", None)
    if code:
        parts.append(f"pgcode={code}")
    diag = getattr(orig, "diag", None)
    if diag is not None:
        for attr in ("sqlstate", "message_primary", "message_detail"):
            value = getattr(diag, attr, None)
            if value:
                parts.append(f"{attr}={value}")
    return " ".join(parts)


def log_db_activity(bind: Engine) -> None:
    """Log every session on this database: who holds the DDL lock and for how
    long. A deploy that dies mid-ALTER leaves an `idle in transaction` session
    holding the ACCESS EXCLUSIVE lock on `products`; every later deploy then
    waits for it, the managed Postgres sees no activity, suspends the compute
    after five minutes and finally closes the socket."""
    try:
        with bind.connect() as conn:
            rows = conn.execute(text(
                "SELECT pid, state, wait_event_type, wait_event, "
                "round(extract(epoch from (now() - xact_start))) AS xact_age_s, "
                "left(coalesce(query, ''), 70) AS q "
                "FROM pg_stat_activity WHERE datname = current_database() "
                "ORDER BY xact_start NULLS LAST LIMIT 20"
            )).fetchall()
        for pid, state, wait_type, wait_event, age, q in rows:
            print(
                f"[startup] db session pid={pid} state={state} "
                f"wait={wait_type}/{wait_event} age={age}s q={q!r}",
                flush=True,
            )
    except Exception as e:  # noqa: BLE001
        print(f"[startup] db session snapshot failed: {e!r}", flush=True)


def end_stale_transactions(bind: Engine) -> int:
    """End sessions that sit idle inside a transaction — exactly the ones that
    hold the table lock this startup needs. Nothing is lost: an idle-in-
    transaction session has no statement in flight, and the ADD COLUMN pass is
    idempotent and simply runs again."""
    try:
        with bind.connect() as conn:
            rows = conn.execute(text(
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
                "WHERE datname = current_database() "
                "AND pid <> pg_backend_pid() "
                "AND state IN ('idle in transaction', "
                "'idle in transaction (aborted)') "
                "AND now() - state_change > interval '5 seconds'"
            )).fetchall()
        ended = [row[0] for row in rows]
        if ended:
            print(f"[startup] ended stale idle transactions: {ended}", flush=True)
        return len(ended)
    except Exception as e:  # noqa: BLE001
        print(f"[startup] could not end stale transactions: {e!r}", flush=True)
        return 0


def _ensure_schema_columns_once(bind: Engine) -> list[str]:
    """Single attempt at adding every missing column. See ensure_schema_columns."""
    # Release locks held by abandoned idle-in-transaction sessions BEFORE we
    # try to take our own ACCESS EXCLUSIVE lock. Otherwise a single stuck
    # backend from a killed deploy blocks every later deploy for the whole
    # lock_timeout window (3s → 10s after the last change).
    try:
        end_stale_transactions(bind)
        # Also clear plain idle connections left by a previous (killed) deploy:
        # they can still hold ACCESS SHARE locks that block our ALTER.
        with bind.connect() as c:
            c.execution_options(isolation_level="AUTOCOMMIT")
            c.execute(text(
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
                "WHERE datname = current_database() "
                "AND pid <> pg_backend_pid() "
                "AND state IN ('idle', 'idle in transaction', "
                "'idle in transaction (aborted)')"
            ))
    except Exception:  # noqa: BLE001
        pass
    added: list[str] = []
    with bind.begin() as conn:
        if bind.dialect.name == "postgresql":
            conn.execute(text("SET LOCAL lock_timeout = '5s'"))
            conn.execute(text("SET LOCAL statement_timeout = '60s'"))
            # Serialize DDL across concurrent deploys: only one instance runs
            # the schema pass; the others skip and retry later. Without this,
            # two boots (Render zero-downtime) inspect/ALTER the same table at
            # once and one of them waits on the other's lock until timeout.
            got = conn.execute(text(
                "SELECT pg_try_advisory_lock(42424242)"
            )).scalar()
            if not got:
                print("[startup] schema: another instance is upgrading; skipping", flush=True)
                return []
        try:
            # Helper to check table existence without a separate connection.
            def _has_table(tname: str) -> bool:
                if bind.dialect.name != "postgresql":
                    return inspect(bind).has_table(tname)
                r = conn.execute(text(
                    "SELECT 1 FROM information_schema.tables "
                    "WHERE table_schema = current_schema() AND table_name = :t"
                ), {"t": tname}).fetchone()
                return r is not None

            def _existing_columns(tname: str) -> set[str]:
                if bind.dialect.name != "postgresql":
                    return {c["name"] for c in inspect(bind).get_columns(tname)}
                rows = conn.execute(text(
                    "SELECT column_name FROM information_schema.columns "
                    "WHERE table_schema = current_schema() AND table_name = :t"
                ), {"t": tname}).fetchall()
                return {r[0] for r in rows}

            for table, columns in NEW_COLUMNS.items():
                if not _has_table(table):
                    continue
                print(f"[startup] checking columns for {table}", flush=True)
                existing = _existing_columns(table)
                for name, sql_type, default in columns:
                    if name in existing:
                        continue
                    ddl = f"ALTER TABLE {table} ADD COLUMN {name} {sql_type}"
                    if default is not None:
                        ddl += f" DEFAULT {default} NOT NULL"
                    if _alter(conn, ddl):
                        added.append(f"{table}.{name}")
            added += _add_model_columns_missing_from_db(conn, bind)
            added += _widen_encrypted_columns(conn, bind)
        finally:
            if bind.dialect.name == "postgresql":
                try:
                    conn.execute(text("SELECT pg_advisory_unlock(42424242)"))
                except Exception:  # noqa: BLE001
                    pass
    return added


def ensure_schema_columns(bind: Engine | None = None, attempts: int = 3) -> list[str]:
    """Add every missing column from NEW_COLUMNS (plus any model column the
    curated list forgot, via the safety net). Returns the ones added (empty
    list when the schema is already up to date).

    A managed Postgres (Render free / Neon) may drop the connection mid-run
    ("SSL connection has been closed unexpectedly") on a cold or sleeping
    instance. The whole pass is retried a few times with a fresh connection
    before giving up — each attempt is idempotent, so a partial first run
    (some columns added) is safe to resume.
    """
    # Startup DDL runs on the direct (non-pooler) host — see schema_engine().
    bind = bind or schema_engine()
    global _PRODUCT_DESCRIPTION
    last_exc: Exception | None = None
    for attempt in range(1, attempts + 1):
        try:
            added = _ensure_schema_columns_once(bind)
            if "products.description" in added:
                _PRODUCT_DESCRIPTION = True
            return added
        except Exception as e:
            last_exc = e
            if not _is_transient_schema_error(e) or attempt == attempts:
                raise
            wait = 2 * attempt
            print(
                f"[startup] schema upgrade transient error (attempt "
                f"{attempt}/{attempts}): {e!r}; retrying in {wait}s"
            )
            time.sleep(wait)
    # Unreachable, but keeps type checkers happy.
    assert last_exc is not None
    raise last_exc


def _alter(conn, ddl: str) -> bool:
    """Run one ADD COLUMN. A column another instance already added (two
    deploys booting at the same second on Postgres) must not kill startup —
    every other error still does."""
    started = time.monotonic()
    try:
        conn.execute(text(ddl))
        print(
            f"[startup] schema DDL done in {time.monotonic() - started:.1f}s {ddl}",
            flush=True,
        )
        return True
    except Exception as e:  # pragma: no cover - depends on deploy timing
        elapsed = time.monotonic() - started
        message = str(e).lower()
        if "duplicate" in message or "already exists" in message:
            print(f"[startup] schema: skipped (already applied) {ddl}")
            return False
        print(
            f"[startup] schema DDL failed after {elapsed:.1f}s: {ddl} :: "
            f"{pg_error_detail(e)} {e!r}",
            flush=True,
        )
        diagnose_ddl_blockers(ddl)
        raise


def _widen_encrypted_columns(conn, bind: Engine) -> list[str]:
    """يوسّع أعمدة التشفير لـTEXT قبل أول كتابة ciphertext فيها.

    `EncryptedString`/`EncryptedDecimal` بيكتبوا نصًا أطول من `VARCHAR(30)`
    والأرقام `NUMERIC` مش بتقبل نص أصلًا. المرحلة A كانت بتتوسّع من أداة
    الترحيل، لكن ده كان بيتطلب ترتيب نشر دقيق؛ من المرحلة B (مبالغ المرتبات)
    بقى التوسيع جزء من إقلاع Postgres نفسه: idempotent، داخل نفس قفل الـschema،
    وبيتحقق من نوع العمود في `information_schema` قبل أي ALTER.

    الفشل هنا مش بيوقف الإقلاع (السيرفر لازم يفضل شغّال) لكنه بيتطبع بوضوح —
    وأول ما القفل يتحرّر التشغيل اللي بعده بيكمّله.
    """
    from app.encrypted_fields import all_fields

    if bind.dialect.name != "postgresql":
        return []  # SQLite تايبليس ديناميكيًا — بيقبل النص في نفس العمود
    widened: list[str] = []
    for field in all_fields():
        try:
            row = conn.execute(text(
                "SELECT data_type FROM information_schema.columns "
                "WHERE table_schema = current_schema() "
                "AND table_name = :t AND column_name = :c"
            ), {"t": field.table, "c": field.column}).fetchone()
            if row is None or row[0] == "text":
                continue
            conn.execute(text(
                f"ALTER TABLE {field.table} ALTER COLUMN {field.column} "
                f"TYPE TEXT USING {field.column}::text"
            ))
            widened.append(f"{field.table}.{field.column}")
            print(
                f"[startup] widened encrypted column to TEXT: "
                f"{field.table}.{field.column} (was {row[0]})",
                flush=True,
            )
        except Exception as e:  # noqa: BLE001 — ما نوقّفش السيرفر عشان عمود
            print(
                f"[startup] could not widen {field.table}.{field.column}: "
                f"{pg_error_detail(e)} {e!r}",
                flush=True,
            )
    return widened


def _add_model_columns_missing_from_db(conn, bind: Engine) -> list[str]:
    """Safety net: a model column that NEW_COLUMNS forgot is invisible in the
    live database and every SELECT/INSERT/RETURNING of that model then fails
    (the mobile app saw HTTP 500 when saving an invoice with a new item name,
    because `products.description` was never added to the curated list).

    The column is added with the type the model declares, NULLable — Postgres
    adds such a column without rewriting the table, and existing rows read as
    NULL instead of breaking the whole table. A loud line in the deploy log
    asks for a curated DEFAULT in NEW_COLUMNS when one is needed.
    """
    from app import models as _models  # noqa: F401 — register every mapped table
    from app.models.base import Base
    added: list[str] = []
    for table in Base.metadata.sorted_tables:
        if bind.dialect.name == "postgresql":
            has = conn.execute(text(
                "SELECT 1 FROM information_schema.tables "
                "WHERE table_schema = current_schema() AND table_name = :t"
            ), {"t": table.name}).fetchone() is not None
            if not has:
                continue
            existing = {r[0] for r in conn.execute(text(
                "SELECT column_name FROM information_schema.columns "
                "WHERE table_schema = current_schema() AND table_name = :t"
            ), {"t": table.name}).fetchall()}
        else:
            insp = inspect(bind)
            if not insp.has_table(table.name):
                continue
            existing = {c["name"] for c in insp.get_columns(table.name)}
        print(f"[startup] safety-net checking {table.name}", flush=True)
        for column in table.columns:
            if column.name in existing:
                continue
            sql_type = column.type.compile(dialect=bind.dialect)
            if not _alter(
                conn, f"ALTER TABLE {table.name} ADD COLUMN {column.name} {sql_type}"
            ):
                continue
            print(
                f"[startup] schema safety net added {table.name}.{column.name} "
                f"({sql_type}) — add it to NEW_COLUMNS with the correct DEFAULT"
            )
            added.append(f"{table.name}.{column.name}")
    return added


# فهارس الأداء (البند «سرّع النظام»): كل FK وكل عمود يُستخدم في WHERE/ORDER BY
# يأخذ فهرسًا. Postgres لا يفهرس FK تلقائيًا. إنشاء الفهارس IF NOT EXISTS
# آمن وidempotent. على جداول كبيرة استخدم CONCURRENTLY (خارج transaction).
NEW_INDEXES: list[tuple[str, str, str]] = [
    ("journal_entries", "ix_je_company_date", "company_id, entry_date"),
    ("journal_entry_lines", "ix_jel_entry", "entry_id"),
    ("journal_entry_lines", "ix_jel_account", "account_id"),
    ("sales_invoices", "ix_si_company_date", "company_id, invoice_date"),
    ("sales_invoices", "ix_si_customer", "customer_id"),
    ("sales_invoices", "ix_si_company_customer", "company_id, customer_id"),
    ("purchase_invoices", "ix_pi_company_date", "company_id, invoice_date"),
    ("purchase_invoices", "ix_pi_supplier", "supplier_id"),
    ("purchase_invoices", "ix_pi_company_supplier", "company_id, supplier_id"),
    ("payments", "ix_pay_company_date", "company_id, payment_date"),
    ("payments", "ix_pay_applied_invoice", "applied_invoice_id"),
    ("products", "ix_prod_company", "company_id"),
    ("products", "ix_prod_company_name", "company_id, name"),
    ("customers", "ix_cust_company", "company_id"),
    ("customers", "ix_cust_company_name", "company_id, name"),
    ("suppliers", "ix_supp_company", "company_id"),
    ("suppliers", "ix_supp_company_name", "company_id, name"),
    ("accounts", "ix_acc_company", "company_id"),
    ("wht_deductions", "ix_wht_company_period", "company_id, period"),
    # Patch 12: the sync pull filters company_id + change_seq > cursor.
    ("sales_invoices", "ix_si_company_seq", "company_id, change_seq"),
    ("purchase_invoices", "ix_pi_company_seq", "company_id, change_seq"),
    ("payments", "ix_pay_company_seq", "company_id, change_seq"),
]


def ensure_indexes(bind: Engine) -> list[str]:
    """Create performance indexes (idempotent). Uses autocommit connections so
    Postgres can run CREATE INDEX CONCURRENTLY without a transaction."""
    created: list[str] = []
    is_pg = bind.dialect.name == "postgresql"
    for table, name, cols in NEW_INDEXES:
        try:
            # Autocommit connection: no implicit transaction around the DDL.
            conn = bind.connect().execution_options(isolation_level="AUTOCOMMIT")
            try:
                if is_pg:
                    exists = conn.execute(
                        text("SELECT 1 FROM pg_indexes WHERE indexname = :n"),
                        {"n": name},
                    ).fetchone()
                    if exists:
                        continue
                stmt = f"CREATE INDEX IF NOT EXISTS {name} ON {table} ({cols})"
                if is_pg:
                    stmt = stmt.replace(
                        "CREATE INDEX IF NOT EXISTS",
                        "CREATE INDEX CONCURRENTLY IF NOT EXISTS",
                    )
                try:
                    conn.execute(text(stmt))
                except Exception as e:  # noqa: BLE001
                    msg = str(e).lower()
                    if "cannot run inside a transaction" in msg or "concurrently" in msg:
                        conn.execute(text(
                            f"CREATE INDEX IF NOT EXISTS {name} ON {table} ({cols})"
                        ))
                    else:
                        raise
                created.append(name)
            finally:
                conn.close()
        except Exception as e:  # noqa: BLE001
            print(f"[startup] index {name} skipped: {e!r}", flush=True)
    return created
