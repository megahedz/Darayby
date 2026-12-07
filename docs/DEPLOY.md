# ضرايبي — التشغيل والتثبيت والاستضافة

هذا الملف بيجاوب على الأربع حاجات الأخيرة: التطبيق على المتصفح وإزاي يتثبّت،
قاعدة البيانات المحلية والأونلاين، الاستضافة المجانية والنطاق، وبناء APK/EXE.

---

## 1. التطبيق بقى ويب (PWA) بدل APK

الكود نفسه، بس بيتقدّم للمتصفح. الناتج (`mobile/build/web`) فيه:

- `manifest.json` — اسم التطبيق «ضرايبي»، أيقونات عادية و maskable، `display: standalone`.
- `flutter_service_worker.js` — بيتولّد مع كل بناء ويحفظ ملفات التطبيق على الجهاز،
  فالتطبيق **يفتح بدون إنترنت** حتى بعد ما تقفل الجهاز.
- `index.html` — فيه جسر التثبيت اللي بيخلي زر «تثبيت الآن» جوّه التطبيق
  يفتح نافذة التثبيت الرسمية بتاعة المتصفح.

### خطوات التثبيت

**أندرويد (كروم / إيدج):** افتح الموقع → يظهر زر «تثبيت الآن» في الإعدادات →
أو قائمة المتصفح (⋮) → «تثبيت التطبيق». الأيقونة بتنزل على الشاشة الرئيسية.

**آيفون / آيباد (سفاري):** زر المشاركة (□↑) → «إضافة إلى الشاشة الرئيسية».
(سفاري مابيدعمش نافذة تثبيت، فالتطبيق بيعرض الخطوات دي بنفسه.)

**كمبيوتر (كروم / إيدج):** أيقونة التثبيت (⊕) في شريط العنوان، أو من التطبيق:
الإعدادات → «تثبيت التطبيق على الجهاز» → يبقى نافذة مستقلة في شريط المهام.

> التثبيت بيشتغل على HTTPS فقط (أو localhost). أي استضافة من اللي تحت بتوفّر HTTPS مجانًا.

### بناء الويب محليًا

```bash
cd mobile
flutter build web --release --base-href / --no-web-resources-cdn \
  --dart-define=API_BASE_URL=
```

`API_BASE_URL` فاضي = الطلبات تروح لنفس نطاق الصفحة (لما الـ API والواجهة على
نفس السيرفر). لو الـ API على نطاق تاني، اكتب رابطه كامل:

```bash
flutter build web --release --base-href / \
  --dart-define=API_BASE_URL=https://api.darayby.work.gd
```

---

## 2. قاعدة البيانات: محلية + أونلاين

### إزاي بتشتغل

| الطبقة | المكان | الوظيفة |
|---|---|---|
| قاعدة البيانات الرسمية | السيرفر (PostgreSQL) | المصدر الوحيد للحقيقة المحاسبية |
| كاش القراءة | الجهاز (`localStorage` على المتصفح، SQLite على APK/EXE) | آخر نسخة من كل شاشة — عشان تفتح وتشتغل بدون نت |
| طابور الكتابة | الجهاز | كل عملية تتعمل بدون نت تتخزن بالترتيب وتترفع لوحدها |

- **بدون نت:** التطبيق بيفتح، الشاشات بتعرض آخر بيانات محفوظة، وأي عملية جديدة
  (بيع/شراء/مصروف/سداد) بتتحفظ محليًا مع رسالة واضحة.
- **أول ما النت يرجع:** الطابور بيترفع FIFO أوتوماتيك (حدث اتصال + مؤقت كل 20 ثانية)،
  وفيه زر «مزامنة الآن» في اللافتة العلوية.
- **الترقيم:** أرقام الفواتير والقيمة الضريبية النهائية بتتحسب على السيرفر وقت الرفع،
  فلازم النت في لحظة إنشاء الفاتورة لو محتاج رقم رسمي فوري.
- **الرفض:** لو السيرفر رفض عملية (4xx — صلاحية أو بيانات غير صحيحة) بتتشال من
  الطابور بدل ما تفضل تتعاد للأبد، ورسالة الخطأ بتظهر للمستخدم وقت الرفع.

> القاعدة نفسها (PostgreSQL) بقت على السيرفر مقصودة: الأجهزة المتعددة لنفس المشروع
> لازم تشوف نفس الأرقام. النسخة المحلية كاش + طابور، مش قاعدة مستقلة تتفرّع.

---

## 3. الاستضافة المجانية

### الرابط الشغال دلوقتي (بدون أي إعداد)

**https://darayby.onrender.com**

نفس خدمة Render اللي شغالة أصلًا بتقدّم الواجهة والـ API من نفس النطاق:
نسخة الويب المبنية (`flutter build web --release --base-href /`) متضمنة في
`backend/app/static/web/`، و`backend/app/main.py` بيكتشفها تلقائيًا ويقدّمها من
`/` بعد كل مسارات الـ API. يعني مفيش CORS، ومفيش خدمة استضافة تانية، ومفيش DNS.

- التحديث: بعد أي تعديل في الواجهة، أعد بناء الويب وانقل `mobile/build/web` إلى
  `backend/app/static/web/` (استبعد `.last_build_id` و`*.symbols` وسكربتات
  `skwasm` لتوفير الحجم)، وبعدها commit + push — Render بينشر لوحده.
- الخطة المجانية بتنام بعد خمول؛ أول فتح ممكن ياخد ~45 ثانية.
- نطاق مخصص: Render → Settings → Custom Domains، وCNAME عند مزوّد الـ DNS.

### التوصية الحالية (كلها مجانية)

| الجزء | الخدمة | ليه |
|---|---|---|
| واجهة الويب (PWA) | **GitHub Pages** (موجود في الـ workflow) | مجاني، HTTPS، ربط نطاق مخصص |
| الـ API | **Render** (خطة Free) | الباكند Python/ FastAPI جاهز في `render.yaml` |
| قاعدة البيانات | **Neon** (Postgres مجاني) | لا يتأثر بإعادة نشر Render |

بدائل لو حبيت تجرب: **Cloudflare Pages** للواجهة (أسرع وأفضل توزيع جغرافي،
وربط نطاق بسيط)، و**Koyeb** أو **Fly.io** للـ API.

### ملاحظة مهمة عن الخطة المجانية

خدمة Render المجانية بتنام بعد فترة خمول، وأول طلب بعدها ممكن ياخد حتى ~45 ثانية
(التطبيق بيعمل ping عند الفتح ورسالة «السيرفر يستيقظ»). أي عملية بتتعمل في الفترة
دي بتتحفظ في الطابور المحلي وبتترفع أول ما السيرفر يرد — فمش بتضيع.

### لو رابط GitHub Pages بيدّي 404

السبب الفعلي: Pages نفسه مش مفعّل على المستودع (`has_pages: false`)، فالـ workflow
كان بيبني الواجهة ويرفعها كـ artifact بس، وماينشرش حاجة خالص.

والخطوة اللي بتفعّله من داخل الـ workflow مابتنجحش مع `GITHUB_TOKEN`: إنشاء
Pages site عملية إدارة مستودع، والتوكن التلقائي بيرفضها بـ
`Resource not accessible by integration` مهما كتبت في `permissions`.

### الحل (اختر واحد)

**أ — نقرة واحدة (أسهل):** المستودع → **Settings → Pages → Build and deployment →
Source = GitHub Actions** ← **Save**. أي push على `main` بعد كده ينشر الواجهة
تلقائيًا (أو **Actions → Build ضرايبي — APK + Web (PWA) → Run workflow**).

**ب — تلقائي بالكامل:** ضف repository secret اسمه `PAGES_TOKEN` فيه
Personal Access Token (كلاسيك) بصلاحية `repo`. الـ workflow بيستخدمه لو
موجود، وبيفعّل Pages لوحده من غير أي نقرة.

من غير واحد من الاتنين، خطوة **Configure GitHub Pages** بتفشل بهدوء، والـ run
بيكمل أخضر مع تحذير واضح، وملف الويب بيفضل متاح كـ artifact اسمه `darayby-web`
تقدر ترفعه على أي استضافة ثابتة.

### للتأكد إن النشر شغال

1. **Actions → Build ضرايبي — APK + Web (PWA)** → الـ job **web** يكون أخضر،
   والـ job **deploy-web** ظاهر وناجح (مش skipped).
2. الرابط الصح فيه سلاش في الآخر: `https://megahedz.github.io/hesabatak/` — من غيره
   ممكن يطلع 404. وأول نشر ممكن ياخد من دقيقة لدقيقتين.

### كل حاجة على سيرفر واحد (اختياري)

الباكند بيقدر يقدّم ملفات الواجهة كمان، فتكون على نفس النطاق بدون CORS:

```bash
export HESABATAK_WEB_DIR=/path/to/mobile/build/web
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

`/auth`, `/companies`, `/health` تفضل زي ما هي، وأي مسار تاني بيتقدّم من مجلد
الويب. على Render: ابنِ الويب في CI وارفع الملفات مع الباكند، واضبط
`HESABATAK_WEB_DIR` على مسارها.

### النقل لاستضافة مدفوعة لاحقًا

مفيش أي تغيير في الكود مطلوب: نفس `render.yaml`/Dockerfile بيشتغل على خطة مدفوعة،
ونفس بناء الويب بيشتغل على أي استضافة ثابتة. الفرق الوحيد في السرعة (مفيش نوم
للخدمة) وفي حجم قاعدة البيانات.

---

## 4. النطاق `darayby.work.gd`

### الوضع الحالي (من لوحة الـ DNS)

- `darayby.work.gd` → A → `41.35.185.143`
- `www.darayby.work.gd` → CNAME → `darayby.work.gd`

عشان التطبيق يشتغل على النطاق ده، محتاج تشيل الـ A record الحالي (لو مش بيستضيف
حاجة تانية) وتحط مكانه سجل يشاور على الاستضافة:

**السيناريو أ — GitHub Pages (المستخدم في الـ workflow):**

1. في المستودع: Settings → Pages → Source = GitHub Actions، ثم في Custom domain
   اكتب `darayby.work.gd`.
2. أضف ملف `mobile/web/CNAME` فيه سطر واحد: `darayby.work.gd`
   (ده اللي بيخلّي البناء ينشر على النطاق ده).
3. في لوحة الـ DNS:
   - احذف الـ A record بتاع `darayby`.
   - أضف **CNAME**: Host = `darayby` → Target = `megahedz.github.io` → TTL 3600.
   - سيب `www` زي ما هو (CNAME لـ `darayby.work.gd`).
4. استنى انتشار الـ DNS (من دقايق لحد ساعة)، وبعدها فعّل **Enforce HTTPS** في Pages.

**السيناريو ب — Cloudflare Pages (أسرع وأفضل للـ PWA):**

1. اعمل مشروع Pages واربطه بالمستودع، أمر البناء:
   `flutter build web --release --base-href /` والمخرَج `mobile/build/web`.
2. من المشروع: Custom domains → أضف `darayby.work.gd`.
3. في لوحة الـ DNS: احذف الـ A record بتاع `darayby`، وأضف CNAME:
   Host = `darayby` → Target = `<project>.pages.dev` → TTL 3600.
   (لوحة الـ DNS هنا بتسمح بـ CNAME على الساب-دومين، فالموضوع مباشر.)

**الـ API على `api.darayby.work.gd`:**

- في Render: Settings → Custom Domain → `api.darayby.work.gd`، وهياديك الهدف.
- في الـ DNS: CNAME، Host = `api` → Target = `<service>.onrender.com`، TTL 3600.
- بعدها ابنِ الواجهة بـ `--dart-define=API_BASE_URL=https://api.darayby.work.gd`.

> HTTPS على النطاق المخصص لازم يشتغل قبل تثبيت الـ PWA — بدونه المتصفح مش هيعرض
> نافذة التثبيت.

---

## 5. بناء APK أو EXE بعد كده

نفس الكود بيفضل Flutter، فتحويله لتطبيق مثبّت سهل:

```bash
# أندرويد (موجود أصلًا في .github/workflows/build-apk.yml)
cd mobile
flutter create --platforms=android --org com.darayby .
flutter build apk --release --dart-define=API_BASE_URL=https://api.darayby.work.gd

# ويندوز (EXE)
flutter create --platforms=windows --org com.darayby .
flutter build windows --release --dart-define=API_BASE_URL=https://api.darayby.work.gd
# الناتج: build/windows/x64/runner/Release/darayby.exe مع ملفاته جنبه
```

- التطبيق المثبّت بيستخدم نفس الكود ونفس طابور المزامنة المحلي (SQLite بدل localStorage).
- الـ workflow بيبني APK تلقائيًا على كل push؛ غيّر اسمه أو عطّله من
  `.github/workflows/build-apk.yml` لو مش محتاجه دلوقتي.
- للـ EXE على CI: أضف job على `windows-latest` بنفس الخطوات (Flutter + `flutter build windows`).

## Patch 6 + 7 — إعداد Render (قبل ما «تواصل معنا» ولوحة الإدارة يشتغلوا)

`render.yaml` بيعلن **أسماء** المتغيرات دي فقط (`sync: false`)؛ القيم تتكتب في
Render → الخدمة `darayby` → Environment، وعمرها ما تتكتب في الكود أو الريبو:

| المتغير | ليه |
| --- | --- |
| `PLATFORM_ADMIN_EMAILS` | إيميل الأدمن الموثّق (يقدر يكون أكتر من واحد بفاصلة). **فاضي = كل `/admin/*` ترجع 404** — اللوحة مقفولة تمامًا. |
| `SUPPORT_TO_EMAIL` | إيميل استلام رسائل «تواصل معنا» عند المالك. |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER` / `SMTP_PASSWORD` / `SMTP_FROM` | إرسال البريد (كود التحقق + رسائل التواصل). Brevo/Resend أو Gmail App Password. |
| `WHATSAPP_TOKEN` / `WHATSAPP_PHONE_ID` / `SUPPORT_WHATSAPP_TO` | اختياري: WhatsApp Business Cloud API. لو ناقص، البريد لوحده يكفي. |

سلوك التسليم:
* كل رسالة تتخزن أول في `support_messages` (`status=new`, `delivery_status=pending`)
  والطلب يرجع فورًا؛ التسليم بعدها في الخلفية.
* فشل التسليم: `delivery_status=failed` + مهمة داخل العملية تعيد المحاولة كل 5
  دقائق (3 محاولات في كل جولة).
* من غير SMTP/واتساب مضبوطين: `delivery_status=skipped` — الطلب **لا يفشل**،
  والرسالة تفضل في صندوق الأدمن.
* لا `wa.me` ولا روابط تكشف رقم المالك في أي مكان: التسليم عبر SMTP أو
  WhatsApp Cloud API الرسمي فقط.

لوحة الإدارة `/admin/*`:
* لازم إيميل موثّق (`/auth/verify-email`) موجود في `PLATFORM_ADMIN_EMAILS`،
  **وتسجيل دخول حديث (≤ 10 دقائق)**، ولو الأدمن فعّل 2FA يبقى الهيدر
  `X-TOTP-Code` مطلوب.
* غير الأدمن ياخد `404` (مش 403)، وكل عرض/فعل يتكتب في `platform_audit_logs`.
* الحقول المعروضة: اسم الشركة، الإيميل، الموبايل، تاريخ التسجيل، آخر ظهور،
  الحالة (أونلاين/نشط/متوقف/جديد)، عدد المستخدمين + إحصائيات مجمّعة + صندوق
  رسائل التواصل. ممنوع أي فاتورة/قيد/رصيد/عميل/مورد/راتب/رقم قومي/بطاقة
  ضريبية/بيانات بنكية/ملفات.

الأعمدة الجديدة (`last_seen_at`, `privacy_accepted_at`, `totp_*`,
`delivery_status` …) تتضاف أوتوماتيك عند الإقلاع (`schema_upgrade.NEW_COLUMNS`)
— من غير خطوة يدوية على قاعدة البيانات.

## إبقاء السيرفر صاحي (Render free) — Patch 13

الخطة المجانية بتنيّم الـ Web Service بعد 15 دقيقة خمول، وأول طلب بعد النوم
بياخد ~45 ثانية. عشان كده عندنا **ثلاث طبقات**، وكل واحدة ليها دور:

### 1. UptimeRobot — خط الدفاع الأول
1. اعمل حساب على https://uptimerobot.com (الخطة المجانية: 50 مراقب، فحص كل 5 دقائق).
2. **Add New Monitor**:
   * Monitor Type: `HTTP(S)`
   * Friendly Name: `Darayby API`
   * URL: `https://darayby.onrender.com/health`
   * Monitoring Interval: `5 minutes`
   * Alert Contacts: إيميلك (فعّل التنبيه من My Settings → Alert Contacts).
3. من Alert Contacts فعّل **Webhook/Email** واختار إن التنبيه يتبعت عند
   `Down` و`Up` — كده تعرف لو الخدمة وقعت أو Render عمل redeploy فاشل.
4. ما تحطّش `/ready` هنا: كل نداء بيفتح اتصال بقاعدة Neon المجانية ويوقّظها
   بدون داعي. `/ready` للتشخيص اليدوي فقط.

### 2. cron على سيرفر المنزل (أو n8n) — طبقة مستقلة عن GitHub
```cron
# كل 4 دقائق: يوقّظ Render، ويبعت تحذير لو الرد مش 200.
*/4 * * * * curl -fsS -m 60 https://darayby.onrender.com/health > /dev/null || echo "Darayby health check FAILED $(date)" | mail -s "Darayby down" you@example.com
```
بديل n8n: **Schedule Trigger** كل 4 دقائق → **HTTP Request** (GET على نفس
الرابط، Timeout 60s) → **IF** `statusCode != 200` → **Email/Slack**.
الطبقة دي مفيدة لأنها مش بتعتمد على GitHub Actions (اللي بيتأخر وقت الزحمة
وممكن يتوقف لو الريبو اتقفل أو الدقائق المجانية خلصت).

### 3. GitHub Actions — احتياطي فقط
`.github/workflows/keep-alive.yml` بقى كل **15 دقيقة** (مش 5) مع تعليق يشرح
ليه: التشغيلات المجدولة best-effort، وفي ريبو خاص بتستهلك دقائق Actions
المجانية بسرعة. الرابط بييجي من **Repository variable** اسمها
`BACKEND_HEALTH_URL` (Settings → Secrets and variables → Actions → Variables)،
والافتراضي هو رابط الإنتاج الحالي. `workflow_dispatch` فاضل للإيقاظ اليدوي.

### فحوصات سريعة
| المسار | الاستخدام | بيعمل إيه |
| --- | --- | --- |
| `GET /health` | المراقبة والـ pre-ping | `{"status":"ok"}` فقط — بدون قاعدة بيانات |
| `GET /ready` | تشخيص يدوي فقط | `SELECT 1` بمهلة 3 ثوانٍ → `{"status":"ok","db":true}` أو 503 |
| `GET /admin/diagnostics` | أدمن المنصة (2FA) | حالة البريد/الواتساب/إعداد الأدمن — كانت في `/health` |

سلوك العميل زي ما هو: التطبيق بيعمل pre-ping على `/health` عند الفتح، ورسالة
«السيرفر بيصحى» بعد 12 ثانية على شاشتي الدخول والتسجيل.
