"""إعدادات مشتركة للسويت.

`APP_MASTER_KEY` هنا **مفتاح اختبار ثابت ومعلن** — مش سر، ومستخدم في السويت
كلها فقط. التشفير مفعّل في الاختبارات عمدًا: أي كتابة لحقل حساس بتمر على
الـTypeDecorator، ولو المفتاح ناقص بتفشل بدل ما تُحفظ نصًا صريحًا.
"""
import base64
import os

os.environ.setdefault("HESABATAK_ALLOW_DEV_SECRET", "1")
os.environ.setdefault(
    "APP_MASTER_KEY",
    base64.urlsafe_b64encode(b"hesabatak-test-key-32-bytes!!!!!").decode(),
)
