"""Patch 12 (Phase A) — Arabic, client-readable rejection codes.

Write endpoints already answer with a specific Arabic message. The offline
client has to decide what to do without a human reading the message: a locked
period or a stock shortage needs a trip to "العمليات المعلّقة", while a
permission that was removed must stop the retry entirely. So every rejection
also carries a stable code.

The mobile contract is additive and version-gated: a request that sends
`Idempotency-Key` (i.e. an offline-capable build) receives the code inside the
JSON body (`{"detail": ..., "code": ..., "code_label": ...}`); older clients
keep the exact `{"detail": "..."}` body they already parse. Every response also
carries `X-Error-Code` for logging/diagnostics.
"""
from __future__ import annotations

CODE_LABELS: dict[str, str] = {
    "period_locked": "الفترة مقفولة بعد التقديم",
    "stock_negative": "المخزون لا يكفي",
    "duplicate_document_number": "رقم المستند مكرر",
    "permission_denied": "الصلاحية اتشالت",
    "validation_error": "بيانات غير صحيحة",
    "idempotency_conflict": "نفس مفتاح التكرار استُخدم لطلب مختلف",
    "idempotency_in_progress": "الطلب ده قيد التنفيذ",
    "auth_required": "الجلسة انتهت — سجّل الدخول",
    "not_found": "العنصر غير موجود",
    "rate_limited": "محاولات كتير — استنى شوية",
    "server_error": "خطأ داخلي في الخادم",
}


def classify(message: str, status_code: int) -> str:
    """Map an existing Arabic rejection message to a stable code.

    Kept deliberately keyword-based: the accounting engine raises Arabic
    messages, and rewording every raise site would be a much bigger, riskier
    change than classifying them in one place.
    """
    text = (message or "").strip()
    if status_code == 401:
        return "auth_required"
    if status_code == 404:
        return "not_found"
    if status_code == 429:
        return "rate_limited"
    if status_code >= 500:
        return "server_error"
    if "مقفول" in text:
        return "period_locked"
    if "مخزون" in text and any(word in text for word in ("سالب", "لا يكفي", "مش كافي", "غير كاف", "أكبر من الرصيد")):
        return "stock_negative"
    if "مكرر" in text or "duplicate" in text.lower():
        return "duplicate_document_number"
    if "صلاحيتك" in text or "صلاحية" in text or status_code == 403:
        return "permission_denied"
    return "validation_error"


def code_label(code: str) -> str:
    return CODE_LABELS.get(code, "")


def envelope(detail: str, code: str | None = None) -> dict:
    """The JSON body for an offline-capable client."""
    code = code or classify(detail, 400)
    return {"detail": detail, "code": code, "code_label": code_label(code)}
