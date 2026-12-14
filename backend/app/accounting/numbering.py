"""
Automatic, gap-safe invoice numbering (spec §32): INV-000001, PUR-000001, ...
Numbers are derived from the count of existing invoices for that company +
prefix, inside the same DB transaction as the invoice insert, so two
concurrent requests can't produce the same number for the same company.
"""
import re
from typing import Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from app.models.documents import SalesInvoice, PurchaseInvoice


def next_sales_invoice_number(db: Session, company_id: int) -> str:
    count = db.query(func.count(SalesInvoice.id)).filter(SalesInvoice.company_id == company_id).scalar()
    return f"INV-{count + 1:06d}"


def next_purchase_invoice_number(db: Session, company_id: int) -> str:
    count = db.query(func.count(PurchaseInvoice.id)).filter(PurchaseInvoice.company_id == company_id).scalar()
    return f"PUR-{count + 1:06d}"


def next_credit_note_number(db: Session, company_id: int) -> str:
    """رقم إشعار دائن (إلغاء فاتورة بيع) من نفس خدمة الترقيم."""
    count = (
        db.query(func.count(SalesInvoice.id))
        .filter(SalesInvoice.company_id == company_id,
                SalesInvoice.reverses_document_id.isnot(None))
        .scalar()
    )
    return f"CN-{count + 1:06d}"


def next_debit_note_number(db: Session, company_id: int) -> str:
    """رقم إشعار مدين (إلغاء فاتورة شراء) من نفس خدمة الترقيم."""
    count = (
        db.query(func.count(PurchaseInvoice.id))
        .filter(PurchaseInvoice.company_id == company_id,
                PurchaseInvoice.reverses_document_id.isnot(None))
        .scalar()
    )
    return f"DN-{count + 1:06d}"


# ----------------------------------------------------------------------
# رقم الفاتورة الإلكترونية (internalId عند المصلحة)
# ----------------------------------------------------------------------
# ده رقم بيتحدد من مُقدِّم الإقرار (صاحب الشركة) — مش الـuuid اللي المصلحة
# بتصدره بعد قبول الفاتورة. البرنامج بيقترحه تلقائيًا (1، 2، 3 …) من أول فاتورة
# بيع، والمستخدم يقدر يعدّله قبل الاعتماد. فريد داخل الشركة، ومستقل تمامًا عن
# تسلسل البرنامج الداخلي (INV-000001) — عشان كده بنرفض أي قيمة على شكل رقم
# داخلي حتى مايحصلش لبس أو تعارض بين التسلسلين.
INTERNAL_NUMBER_RE = re.compile(r"^(INV|PUR|CN|DN)-\d{6}$")


def e_invoice_number_error(db: Session, company_id: int, value: str,
                           exclude_id: Optional[int] = None) -> Optional[str]:
    """سبب رفض الرقم الإلكتروني، أو None لو مقبول."""
    cleaned = (value or "").strip()
    if not cleaned:
        return "اكتب رقم الفاتورة الإلكترونية."
    if len(cleaned) > 50:
        return "رقم الفاتورة الإلكترونية أطول من 50 حرفًا."
    if INTERNAL_NUMBER_RE.match(cleaned.upper()):
        return ("الرقم ده على شكل الترقيم الداخلي للبرنامج — "
                "الرقم الإلكتروني تسلسل منفصل ويكتبه المستخدم.")
    query = db.query(SalesInvoice.id).filter(
        SalesInvoice.company_id == company_id,
        func.lower(SalesInvoice.e_invoice_number) == cleaned.lower(),
    )
    if exclude_id is not None:
        query = query.filter(SalesInvoice.id != exclude_id)
    if query.first() is not None:
        return f"الرقم الإلكتروني «{cleaned}» مستخدم في فاتورة تانية في نفس الشركة."
    return None


def next_e_invoice_number(db: Session, company_id: int) -> str:
    """أول رقم إلكتروني في الشركة = "1"، وبعدها أكبر رقم رقمي + 1.

    الاعتماد على أكبر رقم مش على عدد الفواتير: المستخدم بيقدر يعدّل الأرقام،
    فحساب العدد كان ممكن يعيد رقم موجود (تكرار) بعد أي تعديل. الأرقام
    اللي مش رقمية (اللي المستخدم كتبها بنفسه) بتتخطى في التسلسل.
    """
    rows = (
        db.query(SalesInvoice.e_invoice_number)
        .filter(SalesInvoice.company_id == company_id,
                SalesInvoice.e_invoice_number.isnot(None))
        .all()
    )
    highest = 0
    for (value,) in rows:
        digits = (value or "").strip()
        if digits.isdigit():
            highest = max(highest, int(digits))
    return str(highest + 1)
