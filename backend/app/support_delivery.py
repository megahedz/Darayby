"""
تسليم رسائل «تواصل معنا» وأكواد التحقق — من غير ما بيانات المالك تلمس
الكود أو الريبو أو أي استجابة API.

بيانات المالك (إيميل الاستلام/رقم واتساب) موجودة فقط كمتغيرات بيئة على Render:
  SUPPORT_TO_EMAIL      إيميل المالك اللي توصله الرسايل
  SMTP_HOST, SMTP_PORT, SMTP_USER, SMTP_PASSWORD, SMTP_FROM
  (اختياري) WHATSAPP_TOKEN, WHATSAPP_PHONE_ID, SUPPORT_WHATSAPP_TO

مسار الرسالة:
  1. التطبيق يستدعي POST /companies/{id}/support/messages فقط.
  2. السيرفر يخزّنها في support_messages (status=new, delivery_status=pending).
  3. التسليم في الخلفية (BackgroundTasks) بإعادة محاولة حتى 3 مرات.
  4. لو فشل التسليم: delivery_status=failed، ومهمة دورية بتعيد المحاولة.
  5. لو مفيش SMTP/واتساب مضبوطين: delivery_status=skipped — الطلب نفسه
     ما بيفشلش، والرسالة بتفضل محفوظة تظهر في صندوق الأدمن.
"""
from __future__ import annotations

import html
import logging
import os
import re
import smtplib
import time
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage

from sqlalchemy.orm import Session

TOPIC_LABELS = {
    "inquiry": "استفسار",
    "problem": "مشكلة في البرنامج",
    "suggestion": "اقتراح",
    "service_training": "طلب خدمة / تدريب",
    "other": "أخرى",
}

RATE_PER_HOUR = 3
RATE_PER_DAY = 10
MAX_DELIVERY_ATTEMPTS = 3
RETRY_ROUNDS = 3          # مهمة إعادة المحاولة: 3 محاولات × 3 جولات
CHANNEL_LABELS = {"email": "إيميل", "whatsapp": "واتساب"}

logger = logging.getLogger("app.support_delivery")


def _env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def _clean_header(value: object) -> str:
    """حماية من حقن الهيدر: أي CR/LF يتحول مسافة، والطول محدود."""
    return re.sub(r"[\r\n]+", " ", str(value or "")).strip()[:320]


def email_configured() -> bool:
    """البريد جاهز لو فيه API key لـ Brevo (HTTP على 443) أو SMTP كامل.

    Render بيسدّ بورتات SMTP الصادرة (25/465/587) على كثير من الخطط، فـ
    SMTP بيفشل بصمت. `BREVO_API_KEY` بيمشي على HTTPS (443) ويفضل هو
    الطريق الأساسي، وSMTP بيبقى بديل.
    """
    return bool(_env("BREVO_API_KEY")
                or (_env("SMTP_HOST") and _env("SUPPORT_TO_EMAIL")))


def whatsapp_configured() -> bool:
    return bool(_env("WHATSAPP_TOKEN") and _env("WHATSAPP_PHONE_ID")
                and _env("SUPPORT_WHATSAPP_TO"))


# ------------------------------------------------------------------ sending
def _split_sender(raw: str) -> tuple[str, str]:
    """«الاسم <mail@x>» → (الاسم، الإيميل)؛ غير كده الاسم فاضي."""
    text = _clean_header(raw)
    if "<" in text and ">" in text:
        name, _, rest = text.partition("<")
        return name.strip(), rest.split(">", 1)[0].strip()
    return "", text


def _brevo_api_send(to: str, subject: str, body: str,
                    reply_to: str | None = None) -> tuple[bool, str] | None:
    """Brevo HTTP API على 443 — مفيش بورتات SMTP ولا حجب من Render.

    None = مفيش BREVO_API_KEY (نسيب SMTP يتولى)، غير كده (نجح؟، السبب).
    السبب بييجي من Brevo نفسه ومفيهوش المفتاح — بيقول صريح لو الـ
    sender مش موثّق أو الإيميل غلط، فالتشخيص ما يحتاجش لوحة Render.
    """
    key = _env("BREVO_API_KEY")
    if not key:
        return None
    to = _clean_header(to)
    if not to:
        return False, "مفيش إيميل مستلم"
    name, sender_email = _split_sender(
        _env("SMTP_FROM") or _env("SUPPORT_TO_EMAIL") or _env("SMTP_USER"))
    if not sender_email or "@" not in sender_email:
        logger.warning("[support] brevo credentials set but sender email is missing/invalid")
        return False, "SMTP_FROM مش صالح (مثال: ضرايبي <mail@example.com>)"
    payload: dict[str, object] = {
        "sender": {"email": sender_email, **({"name": name} if name else {})},
        "to": [{"email": to}],
        "subject": _clean_header(subject),
        "textContent": body,
    }
    if reply_to:
        payload["replyTo"] = {"email": _clean_header(reply_to)}
    try:
        import httpx
        res = httpx.post(
            "https://api.brevo.com/v3/smtp/email",
            headers={"api-key": key, "accept": "application/json"},
            json=payload,
            timeout=20,
        )
    except Exception as exc:  # noqa: BLE001 — never leak keys to users
        logger.warning("[support] brevo api delivery failed (%s)", exc.__class__.__name__)
        return False, f"الاتصال بـ Brevo فشل: {exc.__class__.__name__}"
    if res.status_code >= 300:
        # جسم خطأ Brevo مفيهوش المفتاح — يوضح السبب (sender غير موثّق مثلًا).
        logger.warning("[support] brevo api rejected: %s %s",
                       res.status_code, res.text[:300])
        return False, f"Brevo رفض ({res.status_code}): {res.text[:300]}"
    return True, f"Brevo قبل الرسالة ({res.status_code})"


def _send_via_brevo_api(to: str, subject: str, body: str,
                        reply_to: str | None = None) -> bool | None:
    outcome = _brevo_api_send(to, subject, body, reply_to)
    return None if outcome is None else outcome[0]


def send_email_result(to: str, subject: str, body: str) -> tuple[bool, str]:
    """زيه زي send_email بس بيرجّع سبب الفشل كمان — للتشخيص من غير لوج."""
    via_api = _brevo_api_send(to, subject, body)
    if via_api is not None:
        return via_api
    if send_email(to, subject, body):
        return True, "اتبعث عبر SMTP"
    return False, "SMTP فشل (Render بيسدّ بورتاته) — ضيف BREVO_API_KEY"


def send_email(to: str, subject: str, body: str, reply_to: str | None = None) -> bool:
    """إرسال بريد نصّي بسيط عبر Brevo HTTP API أو SMTP. False لو فشل."""
    via_api = _send_via_brevo_api(to, subject, body, reply_to)
    if via_api is not None:
        return via_api
    host = _env("SMTP_HOST")
    to = _clean_header(to)
    if not host or not to:
        return False
    try:
        port = int(_env("SMTP_PORT", "587") or 587)
    except ValueError:
        port = 587
    user = _env("SMTP_USER")
    password = _env("SMTP_PASSWORD")
    sender = _env("SMTP_FROM") or user or "no-reply@localhost"

    msg = EmailMessage()
    msg["From"] = _clean_header(sender)
    msg["To"] = to
    msg["Subject"] = _clean_header(subject)
    if reply_to:
        msg["Reply-To"] = _clean_header(reply_to)
    msg.set_content(body)

    server = None
    try:
        if port == 465:
            server = smtplib.SMTP_SSL(host, port, timeout=20)
        else:
            server = smtplib.SMTP(host, port, timeout=20)
            server.starttls()
        if user:
            server.login(user, password)
        server.send_message(msg)
        return True
    except Exception as exc:  # noqa: BLE001 — never leak SMTP details to users
        # نوع الخطأ + نصه يوضح السبب في لوج Render (بورتات محجوبة/بيانات غلط)
        # — من غير الباسورد نفسه.
        logger.warning("[support] smtp delivery failed: %s: %s",
                       exc.__class__.__name__, str(exc)[:200])
        return False
    finally:
        if server is not None:
            try:
                server.quit()
            except Exception as exc:  # noqa: BLE001 — إغلاق أفضل جهد
                logger.debug("[support] smtp quit failed: %s", exc.__class__.__name__)


def send_whatsapp(text: str) -> bool:
    """إرسال عبر WhatsApp Business Cloud API الرسمي.

    ما بنستخدمش wa.me أو روابط الويب: أي رابط يكشف رقم المالك للمستخدم.
    الرسائل اللي بيبدأها البيزنس تحتاج قالب (template) معتمد من Meta — لو
    مش مضبوط، الدالة ترجع False بهدوء والبريد يفضل هو الأساس.
    """
    token = _env("WHATSAPP_TOKEN")
    phone_id = _env("WHATSAPP_PHONE_ID")
    to = _env("SUPPORT_WHATSAPP_TO")
    if not (token and phone_id and to):
        return False
    try:
        import httpx
        res = httpx.post(
            f"https://graph.facebook.com/v20.0/{phone_id}/messages",
            headers={"Authorization": f"Bearer {token}"},
            json={
                "messaging_product": "whatsapp",
                "to": to,
                "type": "text",
                "text": {"body": text[:4000]},
            },
            timeout=15,
        )
        return res.status_code < 300
    except Exception as exc:  # noqa: BLE001
        print(f"[support] whatsapp delivery failed ({exc.__class__.__name__})", flush=True)
        return False


def build_support_email(message, user, company) -> tuple[str, str]:
    """(الموضوع، النص) — كل بيانات المستخدم داخلة مهربة HTML، والهيدرز منظفة."""
    topic_label = TOPIC_LABELS.get(message.topic, message.topic)
    company_name = getattr(company, "name", None) or "شركة"
    subject = f"[ضرايبي] {topic_label} — {company_name}"

    safe_message = html.escape(message.message or "")
    channel = CHANNEL_LABELS.get(message.reply_channel, message.reply_channel)
    lines = [
        "رسالة جديدة من «تواصل معنا» داخل التطبيق",
        "",
        f"الموضوع: {topic_label}",
        "",
        "الرسالة:",
        safe_message,
        "",
        "من:",
        f"- الاسم: {getattr(user, 'full_name', '') or 'مستخدم'}",
        f"- الشركة: {company_name}",
        f"- رقم المستخدم: {getattr(user, 'id', '')}",
        "",
        f"يرد عليه عبر: {channel} — {message.reply_contact or 'غير محدد'}",
        f"إصدار التطبيق: {message.app_version or 'غير معروف'}",
        f"المنصة: {message.platform or 'غير معروفة'}",
        f"الوقت: {datetime.now(timezone.utc).isoformat(timespec='seconds')}",
        "",
        "— تُسلَّم تلقائيًا؛ لا ترد على هذا البريد مباشرة، استخدم بيانات الرد أعلاه.",
    ]
    return subject, "\n".join(lines)


# --------------------------------------------------------------- anti-abuse
def support_rate_limit_error(db: Session, user_id: int) -> str | None:
    """3 رسائل/ساعة و10/يوم لكل مستخدم — نص عربي جاهز للعرض."""
    from app.models.company import SupportMessage
    now = datetime.now(timezone.utc)
    per_hour = (
        db.query(SupportMessage)
        .filter(SupportMessage.user_id == user_id,
                SupportMessage.created_at >= now - timedelta(hours=1))
        .count()
    )
    if per_hour >= RATE_PER_HOUR:
        return "بعتّ 3 رسائل في آخر ساعة — استنى شوية وجرّب تاني."
    per_day = (
        db.query(SupportMessage)
        .filter(SupportMessage.user_id == user_id,
                SupportMessage.created_at >= now - timedelta(hours=24))
        .count()
    )
    if per_day >= RATE_PER_DAY:
        return "وصلت الحد اليومي (10 رسائل) — جرّب تاني بكرة."
    return None


def is_duplicate_message(db: Session, user_id: int, message: str) -> bool:
    """نفس النص مرتين في أقل من دقيقة = ضغطة مكررة."""
    from app.models.company import SupportMessage
    since = datetime.now(timezone.utc) - timedelta(minutes=1)
    return (
        db.query(SupportMessage.id)
        .filter(SupportMessage.user_id == user_id,
                SupportMessage.created_at >= since,
                SupportMessage.message == message)
        .first()
        is not None
    )


# ----------------------------------------------------------------- delivery
def deliver_support_message(db: Session, message_id: int) -> str:
    """تسليم رسالة محفوظة: بريد أولًا، ثم واتساب لو البريد مش مضبوط/فشل."""
    from app.models.company import SupportMessage, User, Company

    msg = db.get(SupportMessage, message_id)
    if msg is None:
        return "missing"
    user = db.get(User, msg.user_id)
    company = db.get(Company, msg.company_id)
    subject, body = build_support_email(msg, user, company)
    reply_to = msg.reply_contact if msg.reply_channel == "email" else None

    emailed = False
    if email_configured():
        for attempt in range(1, MAX_DELIVERY_ATTEMPTS + 1):
            msg.delivery_attempts = (msg.delivery_attempts or 0) + 1
            db.commit()
            emailed = send_email(_env("SUPPORT_TO_EMAIL"), subject, body, reply_to)
            if emailed:
                break
            if attempt < MAX_DELIVERY_ATTEMPTS:
                time.sleep(attempt)  # 1s ثم 2s — لا ننتظر طويلًا داخل الطلب

    whatsapped = False
    if not emailed:
        whatsapped = send_whatsapp(body)

    if emailed or whatsapped:
        msg.delivery_status = "sent"
        msg.delivery_error = None
    elif not email_configured() and not whatsapp_configured():
        msg.delivery_status = "skipped"
        msg.delivery_error = None
    else:
        msg.delivery_status = "failed"
        msg.delivery_error = "delivery failed (smtp/whatsapp)"[:255]
    db.commit()
    return msg.delivery_status


def deliver_in_new_session(message_id: int) -> str:
    """نقطة دخول BackgroundTasks: جلسة DB مستقلة لأن المهمة بتشتغل بعد الرد."""
    from app.models.base import SessionLocal
    db = SessionLocal()
    try:
        return deliver_support_message(db, message_id)
    finally:
        db.close()


def retry_failed_support_messages(limit: int = 20) -> int:
    """المهمة الدورية: تعيد محاولة الرسايل اللي فشل تسليمها."""
    from app.models.base import SessionLocal
    from app.models.company import SupportMessage
    if not email_configured() and not whatsapp_configured():
        return 0
    db = SessionLocal()
    sent = 0
    try:
        rows = (
            db.query(SupportMessage)
            .filter(SupportMessage.delivery_status == "failed",
                    SupportMessage.delivery_attempts < MAX_DELIVERY_ATTEMPTS * RETRY_ROUNDS)
            .order_by(SupportMessage.id)
            .limit(limit)
            .all()
        )
        for row in rows:
            if deliver_support_message(db, row.id) == "sent":
                sent += 1
    finally:
        db.close()
    return sent


# ----------------------------------------------------------- verification
def send_verification_code(email: str, code: str) -> bool:
    """كود تحقق 6 أرقام — نفس مسار SMTP، ومفيش رمز في أي استجابة API."""
    subject = "[ضرايبي] رمز تأكيد الإيميل"
    body = (
        "أهلًا بك في ضرايبي.\n\n"
        f"رمز تأكيد الإيميل بتاعك: {code}\n\n"
        "الرمز صالح 15 دقيقة، وبيتقبل 5 محاولات كحد أقصى.\n"
        "لو ما طلبتش الرمز ده، تجاهل الرسالة.\n"
    )
    if not email_configured():
        # من غير SMTP مفيش بريد بيطلع. بدل ما الحساب يفضل مقفول، الرمز
        # بيتكتب في سجل الخدمة — سجل Render بيشوفه صاحب الخدمة بس، وده
        # مقبول وقت محدود؛ أول ما SMTP يتضبط السطر ده بيتشال لوحده.
        logger.info("[verification] %s -> %s", email, code)
        return False
    sent = send_email(email, subject, body)
    if not sent:
        logger.warning("[verification] sending to %s failed (smtp)", email)
    return sent
