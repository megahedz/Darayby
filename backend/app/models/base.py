"""
Base setup: SQLAlchemy engine/session + shared mixin columns.

ARCHITECTURE (mandatory): the cloud PostgreSQL database on the server is the
ONLY source of truth. The mobile app is a client that talks to this backend
over HTTPS — it never connects to Postgres directly and never stores
accounting data locally as a primary copy.

The connection string comes exclusively from the DATABASE_URL environment
variable (set on Render / your host, e.g. a Neon Postgres URL). Credentials
never live in the code or in the app. SQLite is only the zero-config fallback
for local development and the test suite.

NOTE ON MONEY: we never use float for money. All monetary columns are
Numeric(18, 2) which SQLAlchemy maps to Python's Decimal. Decimal avoids
the binary floating-point rounding errors that are unacceptable in
accounting software.
"""
import os
from datetime import datetime, timezone

from sqlalchemy import BigInteger, create_engine, Column, Integer, DateTime, String, ForeignKey
from sqlalchemy.orm import declarative_base, declared_attr, deferred, sessionmaker


def resolve_database_url(raw: str | None = None) -> str:
    """Resolve the DB connection string from the environment.

    Accepted DATABASE_URL forms (what Neon/Render/Supabase hand you):
      postgresql://<user>:<password>@<host>/<db>?sslmode=require
      postgres://<user>:<password>@<host>/<db>   (legacy scheme, normalized)

    They are normalized to SQLAlchemy's psycopg2 driver form:
      postgresql+psycopg2://<user>:<password>@<host>/<db>?sslmode=require

    sslmode=require is appended automatically for remote hosts that don't
    specify it, so production connections are always encrypted (TLS).
    With no DATABASE_URL set, we fall back to a local SQLite file — for
    development and the pytest suite only; production always sets it.
    """
    url = (raw if raw is not None else os.environ.get("DATABASE_URL", "")) or ""
    url = url.strip()
    # Dashboard-paste accident: the value wrapped in matching single/double
    # quotes (copying "postgres..." with the quotes) would otherwise fall
    # through every branch below and silently count as non-Postgres.
    if len(url) >= 2 and url[0] == url[-1] and url[0] in ("'", '"'):
        url = url[1:-1].strip()
    if not url:
        return "sqlite:///./hesabatak.db"

    if url.startswith("postgres://"):
        url = "postgresql://" + url[len("postgres://"):]

    if url.startswith("postgresql://") and not url.startswith("postgresql+"):
        url = "postgresql+psycopg2://" + url[len("postgresql://"):]

    if url.startswith("postgresql+psycopg2://") and "sslmode=" not in url:
        # host portion: everything after '@' up to '/' or ':'
        host = url.split("@", 1)[-1].split("/", 1)[0].split(":", 1)[0]
        if host not in ("localhost", "127.0.0.1", "::1", "postgres", "db"):
            url += ("&" if "?" in url else "?") + "sslmode=require"

    return url


DATABASE_URL = resolve_database_url()
IS_POSTGRES = DATABASE_URL.startswith("postgresql")


def database_diagnostics() -> str:
    """Masked, safe-to-log description of the DATABASE_URL configuration.

    Rendered into the startup log and the REQUIRE_POSTGRES guard error so a
    failed production deploy explains ITSELF: not set vs wrong scheme —
    without ever printing credentials or the host.
    """
    value = os.environ.get("DATABASE_URL", "").strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        value = value[1:-1].strip()
    if not value:
        return (
            "DIAGNOSIS: DATABASE_URL is NOT set in the environment — add it in "
            "the Render dashboard (Environment) with your Neon/PostgreSQL "
            "connection string, then redeploy."
        )
    scheme = value.split("://", 1)[0]
    if scheme.startswith("postgres"):
        return f"DIAGNOSIS: DATABASE_URL is set and uses scheme '{scheme}://' (looks correct)."
    return (
        f"DIAGNOSIS: DATABASE_URL IS set but its scheme is '{scheme}://' instead "
        "of postgresql:// ('postgres://' is also accepted) — check for typos, "
        "stray quotes, or a SQLite/file path pasted by mistake."
    )

SQLITE_CONNECT_ARGS = {"check_same_thread": False}

POSTGRES_CONNECT_ARGS = {
    # Fail fast instead of hanging for minutes on a sleeping/unreachable managed
    # Postgres (Render free / Neon cold start), and keep the TCP connection
    # alive across long startup work so the server does not drop us mid-ALTER
    # with "SSL connection has been closed unexpectedly".
    "connect_timeout": 10,
    "keepalives": 1,
    "keepalives_idle": 30,
    "keepalives_interval": 10,
    "keepalives_count": 5,
}


# Managed Postgres (Neon/Render) drops idle connections: pre-ping detects dead
# connections transparently and recycle stays below their idle TTL.
_POOL_KWARGS = {"pool_pre_ping": True, "pool_recycle": 280}

engine = create_engine(
    DATABASE_URL,
    connect_args=(
        SQLITE_CONNECT_ARGS if DATABASE_URL.startswith("sqlite")
        else POSTGRES_CONNECT_ARGS
    ),
    **_POOL_KWARGS,
)


def direct_database_url(url: str | None = None) -> str:
    """The resolved URL with the pooler host removed.

    Neon and Render hand out a pooled host (`...-pooler...`) for application
    traffic. A pooled connection is a PgBouncer proxy, and a schema statement
    sent through it could sit on a dead server-side connection: the deploy log
    then showed ALTER TABLE products waiting five minutes and finally "SSL
    connection has been closed unexpectedly" with no SQLSTATE and no session
    holding a lock. Startup DDL is rare and short, so it uses the direct host.
    """
    resolved = resolve_database_url(url)
    if not resolved.startswith("postgresql+psycopg2://"):
        return resolved
    scheme, _, rest = resolved.partition("://")
    userinfo, at, hostpart = rest.rpartition("@")
    host, slash, tail = hostpart.partition("/")
    if "-pooler" not in host:
        return resolved
    return f"{scheme}://{userinfo}{at}{host.replace('-pooler', '')}{slash}{tail}"


_schema_engine = None  # cached: one direct engine for the whole process


def schema_engine():
    """Engine for startup schema work: the direct host when the database URL
    is pooled, otherwise the normal engine. Cached — the retry loop must not
    open a new pool on every attempt."""
    global _schema_engine
    if _schema_engine is not None:
        return _schema_engine
    url = direct_database_url()
    if url == DATABASE_URL and not url.startswith("postgresql"):
        _schema_engine = engine  # SQLite: nothing to work around
        return _schema_engine
    from sqlalchemy.pool import NullPool

    # حدود صارمة للـ DDL: `lock_timeout` يخلي ALTER يفشل في 3 ثواني لو في
    # جلسة ماسكة قفل products (بدل ما يفضل معلّق لانهائي)، و`statement_timeout`
    # يحدّد عمر الجملة كلها. من غيرهم الـ deploy كان يقعد 5 دقايق صامت وينتهي
    # بـ "SSL connection has been closed unexpectedly" بدون أي سبب واضح.
    schema_connect_args = dict(POSTGRES_CONNECT_ARGS)
    schema_connect_args["options"] = (
        "-c lock_timeout=30000 -c statement_timeout=120000 "
        "-c idle_in_transaction_session_timeout=60000"
    )
    schema_connect_args["application_name"] = "darayby-schema"
    # No pooling and no pre-ping for schema work: every statement runs on a
    # brand-new TCP+TLS connection. A reused connection that died silently
    # (half-open after the server or a NAT dropped it) accepts the write on
    # this side and then waits for a reply that never comes — exactly the
    # five minutes of silence and "SSL connection has been closed" seen on
    # every deploy, while no session held a lock and statement_timeout never
    # fired.
    _schema_engine = create_engine(
        url,
        connect_args=schema_connect_args,
        poolclass=NullPool,
    )
    return _schema_engine
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)

Base = declarative_base()


def utcnow():
    return datetime.now(timezone.utc)


class TimestampMixin:
    """created_at / updated_at / deleted_at (soft delete) — required on every table per spec §6."""
    created_at = Column(DateTime(timezone=True), default=utcnow, nullable=False)
    updated_at = Column(DateTime(timezone=True), default=utcnow, onupdate=utcnow, nullable=False)
    deleted_at = Column(DateTime(timezone=True), nullable=True)


class CompanyScopedMixin:
    """company_id — required on every business table per spec §6/§7 for multi-company isolation."""
    company_id = Column(Integer, ForeignKey("companies.id"), nullable=False, index=True)


class SyncableMixin:
    """Patch 12 (Phase A): per-company change sequence for offline delta sync.

    Every row that the mobile/web app mirrors locally carries a
    monotonically increasing `change_seq` (allocated from
    `company_change_counters`, one counter per company). `GET /sync/pull`
    returns rows whose seq is greater than the client cursor, so a client that
    was offline catches up incrementally. It is assigned automatically in
    `app.sync.before_flush`, so no write path can forget it.

    `deferred` is deliberate, for the same reason `products.description` is:
    if a cloud database refuses the startup ALTER, every plain SELECT of the
    table would fail. Deferred keeps the column out of ordinary SELECTs, so
    the screens that never sync keep working; only `/sync/pull` asks for it
    explicitly (it cannot work without it anyway).
    """

    @declared_attr
    def change_seq(cls):  # noqa: N805 — declarative mixin
        return deferred(Column(BigInteger, nullable=True, index=True))
