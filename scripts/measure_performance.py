"""بند 22-0: قياس أداء endpoints على بيانات كبيرة (5,000 فاتورة + 2,000 صنف).

الاستخدام:
    cd backend
    python ../scripts/measure_performance.py
"""
import os
import sys
import time
import base64

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BACKEND = os.path.join(ROOT, "backend")
sys.path.insert(0, BACKEND)

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")
os.environ.setdefault("APP_MASTER_KEY", base64.urlsafe_b64encode(b"hesabatak-test-key-32-bytes!!!!!").decode())

from sqlalchemy import event
from sqlalchemy.orm import Session

from app.models.base import Base, engine, SessionLocal
from app.models import Company
from app.models.inventory import Product
from app.accounting.chart_of_accounts import seed_chart_of_accounts
from app.accounting.erp_chart import seed_erp_chart
from app.accounting.transactions import record_sale
from app.main import dashboard, list_customers, list_products, list_suppliers
from app.accounting.reports import profit_and_loss
from decimal import Decimal

Base.metadata.drop_all(bind=engine)
Base.metadata.create_all(bind=engine)
db: Session = SessionLocal()

company = Company(name="قياس", currency="EGP", inventory_enabled=True)
db.add(company)
db.flush()
seed_chart_of_accounts(db, company.id)
seed_erp_chart(db, company.id)
db.commit()

# 2000 صنف
for i in range(2000):
    db.add(Product(company_id=company.id, name=f"صنف {i}", unit="قطعة",
                   purchase_price=Decimal("10"), selling_price=Decimal("15"),
                   current_stock=Decimal("1000")))
db.commit()

# 5000 فاتورة بيع
for i in range(5000):
    record_sale(db, company_id=company.id, entry_date=__import__("datetime").date.today(),
                amount=Decimal("15"), is_credit=False, method="cash",
                items=[{"product_id": (i % 2000) + 1, "quantity": 1, "unit_price": "15"}])
    if i % 500 == 0:
        db.commit()
db.commit()

query_counter = {"n": 0}


@event.listens_for(engine, "before_cursor_execute")
def _count(conn, cursor, statement, params, context, executemany):
    query_counter["n"] += 1


def measure(label, fn):
    query_counter["n"] = 0
    t0 = time.perf_counter()
    fn()
    dt = (time.perf_counter() - t0) * 1000
    return label, round(dt, 1), query_counter["n"]


today = __import__("datetime").date.today()
ms = today.replace(day=1)
results = []
results.append(measure("dashboard", lambda: dashboard(company.id, start=ms, db=db)))
results.append(measure("customers", lambda: list_customers(company.id, db=db)))
results.append(measure("suppliers", lambda: list_suppliers(company.id, db=db)))
results.append(measure("products", lambda: list_products(company.id, db=db)))
results.append(measure("profit_and_loss", lambda: profit_and_loss(db, company.id, start=ms, end=today)))

print("\nlabel                ms      queries")
for label, ms_, q in sorted(results, key=lambda r: -r[1]):
    print(f"{label:20s} {ms_:8.1f} {q:8d}")

db.close()
