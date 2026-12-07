import enum
from sqlalchemy import (
    Column, Integer, String, Numeric, ForeignKey, Enum, Date, Text, insert,
)
from sqlalchemy.orm import deferred
from .base import Base, SyncableMixin, TimestampMixin, CompanyScopedMixin, utcnow


class ProductCategory(Base, TimestampMixin, CompanyScopedMixin):
    __tablename__ = "product_categories"
    id = Column(Integer, primary_key=True)
    name = Column(String(100), nullable=False)


class Product(Base, TimestampMixin, CompanyScopedMixin, SyncableMixin):
    __tablename__ = "products"

    id = Column(Integer, primary_key=True)
    name = Column(String(150), nullable=False)
    sku = Column(String(50), nullable=True)
    barcode = Column(String(50), nullable=True)
    category_id = Column(Integer, ForeignKey("product_categories.id"), nullable=True)
    unit = Column(String(30), nullable=False, default="قطعة")
    # وصف حر للصنف — `deferred` مقصود: العمود أُضيف للموديل بعد أول نشر ولم
    # يقدر السيرفر يضيفه لقاعدة Neon (الـ ALTER بيفضل معلّق ويتقطع الاتصال)،
    # فكل SELECT/INSERT على products كان يرجع 500 عند إضافة صنف جديد. بـ
    # deferred العمود مش بيتحط في الـ SELECT الافتراضي ولا الـ INSERT إلا لو
    # القيمة اتحددت فعلًا، فالحفظ يشتغل حتى لو العمود لسه مش موجود؛ والقراءة
    # والكتابة بيتمنعوا من `product_description_available()`.
    description = deferred(Column(Text, nullable=True))
    purchase_price = Column(Numeric(18, 2), nullable=False, default=0)  # last/avg cost, used for weighted-average COGS
    selling_price = Column(Numeric(18, 2), nullable=False, default=0)
    current_stock = Column(Numeric(18, 3), nullable=False, default=0)
    minimum_stock = Column(Numeric(18, 3), nullable=False, default=0)
    tax_rate = Column(Numeric(5, 2), nullable=True)


def create_product_row(
    db, *, company_id: int, name: str, sku=None, barcode=None,
    unit: str = "قطعة", description=None, purchase_price=0,
    selling_price=0, minimum_stock=0, product_id=None,
) -> Product:
    """Insert a product even when the `description` column is missing.

    Production regression: `products.description` could not be added to the
    cloud database (the ALTER waits for the table lock and the connection is
    dropped), and the ORM sends every column in an INSERT — so saving a
    product failed with HTTP 500 while the phone was saving an invoice.
    When the column is absent this falls back to a Core INSERT that leaves it
    out: the description is dropped (with a log line) instead of the whole
    operation failing. `product_id` is for the backup restore path.
    """
    from app.schema_upgrade import product_description_available

    fields = {
        "company_id": company_id, "name": name, "sku": sku,
        "barcode": barcode, "unit": unit,
        "purchase_price": purchase_price, "selling_price": selling_price,
        "current_stock": 0, "minimum_stock": minimum_stock,
    }
    if product_id is not None:
        fields["id"] = product_id
    if product_description_available(db.get_bind()):
        product = Product(description=description, **fields)
        db.add(product)
        db.flush()
        return product
    if description:
        print(
            "[products] description dropped — the column is not in this "
            "database yet (see the startup DDL log)",
            flush=True,
        )
    now = utcnow()
    new_id = db.execute(
        insert(Product.__table__)
        .values(created_at=now, updated_at=now, **fields)
        .returning(Product.__table__.c.id)
    ).scalar_one()
    return db.get(Product, new_id)


class StockMovementType(str, enum.Enum):
    PURCHASE_IN = "purchase_in"
    SALE_OUT = "sale_out"
    ADJUSTMENT = "adjustment"


class StockMovement(Base, TimestampMixin, CompanyScopedMixin):
    """
    Immutable log of every stock change, with the weighted-average unit cost
    at the time of the movement — this is what makes COGS auditable instead
    of just a number the app claims.
    """
    __tablename__ = "stock_movements"

    id = Column(Integer, primary_key=True)
    product_id = Column(Integer, ForeignKey("products.id"), nullable=False, index=True)
    movement_date = Column(Date, nullable=False)
    movement_type = Column(Enum(StockMovementType), nullable=False)
    quantity = Column(Numeric(18, 3), nullable=False)          # always positive; direction implied by movement_type
    unit_cost = Column(Numeric(18, 4), nullable=False)          # weighted-average cost at time of movement
    reference_type = Column(String(30), nullable=True)
    reference_id = Column(Integer, nullable=True)
