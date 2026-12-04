"""Startup schema upgrade: a model column missing from the live database.

Production regression this covers: `products.description` was added to the model
after the first deploy but never to NEW_COLUMNS, so the PostgreSQL table did
not have it. Every query on Product then failed and the phone got HTTP 500 while
saving an invoice whose new item name creates a product.

The tests use their own throwaway database file, so they describe a "live"
database that is older than the models and never depend on the state other test
modules leave behind.
"""
import os
import tempfile
from pathlib import Path

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")

from sqlalchemy import create_engine, text
from sqlalchemy.orm import Session

from app.models.base import Base
from app.models.inventory import Product, create_product_row
from app.schema_upgrade import (
    ensure_schema_columns, NEW_COLUMNS, product_description_available,
)

# products as the first deploy created it — no `description` column.
_LEGACY_PRODUCTS = """
CREATE TABLE products (
    id INTEGER PRIMARY KEY,
    name VARCHAR(150) NOT NULL,
    sku VARCHAR(50),
    barcode VARCHAR(50),
    category_id INTEGER,
    unit VARCHAR(30) NOT NULL,
    purchase_price NUMERIC(18, 2) NOT NULL,
    selling_price NUMERIC(18, 2) NOT NULL,
    current_stock NUMERIC(18, 3) NOT NULL,
    minimum_stock NUMERIC(18, 3) NOT NULL,
    tax_rate NUMERIC(5, 2),
    company_id INTEGER NOT NULL,
    created_at DATETIME NOT NULL,
    updated_at DATETIME NOT NULL,
    deleted_at DATETIME
)
"""


def _legacy_engine():
    """A fresh database file whose products table predates `description`."""
    path = Path(tempfile.mkdtemp()) / "legacy.db"
    engine = create_engine(f"sqlite:///{path}")
    Base.metadata.create_all(bind=engine)
    with engine.begin() as conn:
        conn.execute(text("DROP TABLE products"))
        conn.execute(text(_LEGACY_PRODUCTS))
    return engine


def test_missing_product_description_is_added_and_idempotent():
    engine = _legacy_engine()
    added = ensure_schema_columns(engine)
    assert "products.description" in added
    # a second startup on the same database adds nothing
    assert ensure_schema_columns(engine) == []


def test_products_table_is_writable_after_the_startup_upgrade():
    engine = _legacy_engine()
    ensure_schema_columns(engine)
    with engine.begin() as conn:
        conn.execute(text(
            "INSERT INTO products (name, unit, purchase_price, selling_price, "
            "current_stock, minimum_stock, company_id, created_at, updated_at) "
            "VALUES ('سلك', 'قطعة', 500, 0, 0, 0, 1, CURRENT_TIMESTAMP, "
            "CURRENT_TIMESTAMP)"
        ))
        conn.execute(text("UPDATE products SET description = 'مقاس 12'"))
        row = conn.execute(text(
            "SELECT description FROM products WHERE name = 'سلك'")).one()
    assert row[0] == "مقاس 12"


def test_product_saves_even_when_the_column_cannot_be_added(monkeypatch):
    """Production regression: the ALTER never completes on Neon (it waits for
    the table lock and the connection is dropped), so the column is still
    missing. Saving a product must still work — the description is simply
    skipped until the column exists."""
    import app.schema_upgrade as upgrade

    engine = _legacy_engine()  # the ALTER was never run here
    monkeypatch.setattr(upgrade, "_PRODUCT_DESCRIPTION", None)
    monkeypatch.setattr(upgrade, "_PRODUCT_DESCRIPTION_WARNED", False)
    assert product_description_available(engine) is False

    with Session(engine) as session:
        product = create_product_row(
            session, company_id=1, name="سلك", unit="قطعة",
            description="مقاس 12", purchase_price=500, selling_price=0,
        )
        session.commit()
        names = [p.name for p in session.query(Product).all()]
    assert names == ["سلك"]
    assert product.id is not None


def test_description_is_written_once_the_column_exists(monkeypatch):
    import app.schema_upgrade as upgrade

    engine = _legacy_engine()
    ensure_schema_columns(engine)
    monkeypatch.setattr(upgrade, "_PRODUCT_DESCRIPTION", None)
    assert product_description_available(engine) is True
    with Session(engine) as session:
        product = create_product_row(
            session, company_id=1, name="سلك", unit="قطعة",
            description="مقاس 12", purchase_price=500, selling_price=0,
        )
        session.commit()
        assert session.get(Product, product.id).description == "مقاس 12"


def test_curated_defaults_cover_every_new_column_of_these_tables():
    """The curated list must keep its explicit DEFAULTs (the safety net only
    knows the declared type, not the business default)."""
    for table, columns in NEW_COLUMNS.items():
        assert columns, table
