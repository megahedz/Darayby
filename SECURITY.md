# الأمان والتشفير — حساباتك (Darayby)

هذا الملف يوثّق **ما هو مشفّر، وما ليس مشفّرًا ولماذا**، وكيف يُدار المفتاح.
أي تغيير في نطاق التشفير لازم يتحدّث هنا في نفس الـcommit.

## 1) التشفير على مستوى الحقل

### المرحلة A — الهويات (منفّذة)

| الجدول | العمود | المحتوى |
|---|---|---|
| `employees` | `national_id` | الرقم القومي |
| `employees` | `passport_no` / `new_passport_no` | أرقام الجوازات |
| `employees` | `insurance_no` / `work_permit_no` | أرقام التأمينات/التصاريح |
| `employees` | `phone` | موبايل الموظف |
| `customers` | `national_id_or_passport` | هوية العميل |
| `suppliers` | `national_id_or_passport` | هوية المورد |
| `wht_deductions` | `payee_national_id` | هوية المدفوع له في نموذج 41 |

> `employees` لا يحتوي على عمود `mobile`/`email`/`address` أصلًا؛ الحقل
> الشخصي الموجود هو `phone` وهو مشفّر. لو أُضيفت أعمدة اتصال جديدة، تُضاف
> للمرحلة A في `app/encrypted_fields.py` قبل كتابة أي بيانات فيها.

### المرحلة B — المرتبات (منفّذة)

| الجدول | العمود | المحتوى |
|---|---|---|
| `employee_salary_components` | `amount` | مبلغ بند الراتب الثابت |
| `payroll_lines` | `gross` / `insurable_wage` | الأجر الشامل/التأميني |
| `payroll_lines` | `employee_si` / `employer_si` | تأمينات الموظف/صاحب العمل |
| `payroll_lines` | `uhi_employee` / `uhi_employer` | التأمين الصحي |
| `payroll_lines` | `taxable` / `tax` / `ytd_tax_before` | الوعاء/الضريبة/ضريبة السنة |
| `payroll_lines` | `martyrs_fund` / `other_deductions` / `additions` / `net_pay` | الخصومات والصافي |
| `payroll_lines` | `breakdown` | تفصيل الحساب JSON (نفس الأرقام) |
| `payroll_line_items` | `amount` | مبلغ بند السطر |

المبالغ مشفّرة بـ`EncryptedDecimal`: ciphertext في القاعدة، و`Decimal` في
بايثون — كل الحسابات والتقارير شغالة كما هي. **لا يوجد تجميع SQL على الأعمدة
دي** (كل التجميعات في بايثون أصلًا)؛ أي `SUM()` مستقبلي لازم يتعمل في بايثون.

**قرار معتمد: إجماليات `payroll_runs` لا تُشفّر.** السبب أن نفس الأرقام
موجودة في القيود المحاسبية (`journal_entries` / `journal_entry_lines`) وهي
غير مشفّرة بطبيعة الحال — القيد هو مصدر الحقيقة — وتشفير الإجماليات فقط
بينما القيود صريحة يعطي طمأنينة بلا حماية فعلية، ويكسر أي تجميع في SQL
مستقبليًا. الحماية الحقيقية هي منع تسريب القاعدة كاملة (نسخ مشفّرة) وليس
تشفير رقم دون مصدره.

### المرحلة C — البنوك (منفّذة)

| الجدول | العمود |
|---|---|
| `employees` | `bank_account` |
| `suppliers` | `bank_details` |
| `bank_accounts` | `account_number` / `iban` |

## 2) المفتاح

* متغير بيئة واحد: **`APP_MASTER_KEY`** = 32 بايت بترميز base64url/base64.
* التوليد:
  ```bash
  python -c "import secrets,base64;print(base64.urlsafe_b64encode(secrets.token_bytes(32)).decode())"
  ```
  أو `python -c "from app.crypto import generate_master_key;print(generate_master_key())"`.
* يُحفظ في: Render → Environment، ونسخة في مدير كلمات مرور المالك.
  **لا** في الكود، ولا في الريبو، ولا في محادثة، ولا في سجل نشر، ولا في نسخة
  احتياطية غير مشفّرة.
* تُشتقّق منه مفاتيح فرعية بـ HKDF-SHA256: `field/v1` و`backup/v1` و
  `blind-index/v1` (نفس المفتاح، بلا مفتاح إضافي للحفظ).
* ما يُطبع في السجلات هو `key_id` (أول 8 hex من SHA-256 للمفتاح الفرعي) فقط —
  يكشف المفتاح الغلط دون إفشاء أي شيء عنه.

## 3) صيغة القيمة المشفّرة

```
enc:v1:<key_id>:<base64url(nonce || ciphertext || tag)>
```

* AES-256-GCM، nonce عشوائي 12 بايت لكل قيمة.
* AAD = `hesabatak:v1:<table>.<column>` — يمنع نقل ciphertext بين الأعمدة/الجداول.
* النص الفاضي يبقى فاضي (لا معلومة تُخفى).
* أي قيمة لا تبدأ بـ`enc:v1:` تُقرأ كما هي — هذا مقصود حتى يعمل السيرفر قبل
  الترحيل وبعده، لأن الترحيل أمر يدوي.

## 4) سلوك الإقلاع والكتابة

* **الإنتاج (`HESABATAK_ENV=production`): الإقلاع يرفض** لو `APP_MASTER_KEY`
  ناقص أو غير صالح — حتى لو لا يوجد صف مشفّر واحد بعد — برسالة واضحة في سجل
  النشر قبل فتح البورت.
* عند وجود قيم مشفّرة، يفحص الإقلاع صفًا من كل عمود ويفكّه؛ مفتاح لا يطابق
  (`key_id` مختلف) = **رفض إقلاع في الإنتاج**.
* `EncryptedString` (TypeDecorator) **يرفض كتابة نص صريح** لو المفتاح ناقص
  (`CryptoKeyMissing`) — الحماية لا تتعطّل بصمت أبدًا.
* إعادة كتابة قيمة مشفّرة كما هي لا تُشفّر مرتين (تتحقق من `key_id` أولًا).

## 5) ما ليس مشفّرًا (بوعي)

* القيود المحاسبية والأرصدة والفواتير — الجوهر المحاسبي، والتشفير هنا يمنع
  أي تقرير/توازن في SQL. حمايتها هي حماية القاعدة + النسخ.
* `users.phone` / `users.email` — هوية الدخول، عليها قيود `UNIQUE` وبحث تسجيل
  الدخول. تشفيرها يلزمه فهرس عمياء (blind index) وقرار منفصل.
* أسماء الأطراف والموظفين والعناوين (غير المشفّرة حاليًا؛ العناوين عند
  الأطراف بيانات شبه عامة في الفواتير الضريبية).
* استجابات الـAPI وتصديرات Excel/PDF تحتوي النص الصريح بالضرورة (السيرفر
  بيفك عشان يحسب) — التشفير يحمي القرص/النسخ، لا جهازًا مخترقًا يملك المفتاح.
* إجماليات `payroll_runs` (انظر قرار المرحلة B أعلاه).
* ملفات المرفقات المخزّنة خارج القاعدة — النسخ المشفّرة تغطي القاعدة فقط.

## 6) ترحيل البيانات الموجودة (يدوي)

```bash
cd backend
export DATABASE_URL="postgresql://..."
export APP_MASTER_KEY="..."          # نفس مفتاح Render
python -m app.tools.encrypt_existing --list
python -m app.tools.encrypt_existing --dry-run --phase ids   # الافتراضي: بلا كتابة
python -m app.tools.encrypt_existing --apply --yes --phase ids
python -m app.tools.encrypt_existing --verify-only --phase ids
```

بعد كده المرحلتان B وC بنفس الترتيب (كل واحدة بنسخة احتياطية وتجربة استرجاع
قبل ما تبدأ، وشوف `docs/RESTORE.md`):

```bash
python -m app.tools.encrypt_existing --dry-run --phase salaries
python -m app.tools.encrypt_existing --apply --yes --phase salaries
python -m app.tools.encrypt_existing --verify-only --phase salaries
python -m app.tools.encrypt_existing --dry-run --phase bank
python -m app.tools.encrypt_existing --apply --yes --phase bank
python -m app.tools.encrypt_existing --verify-only --phase bank
```

* لا يعمل تلقائيًا مع الإقلاع أبدًا.
* يرفض العمل بدون مفتاح صالح، ويرفض `--apply` لو وجد قيمًا مشفّرة بمفتاح آخر.
* `--apply` يوسّع الأعمدة إلى `TEXT` (Postgres) ثم يشفّر على دفعات، وبعد كل
  دفعة يقرأ آخر صف ويفكّه ويقارنه بالقيمة الأصلية؛ أي اختلاف = توقف.
* **من المرحلة B:** إقلاع Postgres نفسه بيوسّع أي عمود مشفّر لسه مش `TEXT`
  (`_widen_encrypted_columns` في `app/schema_upgrade.py`) — idempotent وداخل
  نفس قفل الـschema — عشان مبالغ `NUMERIC` تقبل ciphertext من أول نشر.
* قبل أي `--apply` على الإنتاج: نسخة احتياطية كاملة + تجربة ترحيل واسترجاع
  على قاعدة تجريبية.
* من GitHub Actions (لأن Render المجاني بلا shell): workflow
  «Encrypt existing fields (manual)» — `workflow_dispatch` بخيار dry-run/apply،
  ويعتمد على السريين `DATABASE_URL` و`APP_MASTER_KEY`، والـapply يحتاج كتابة
  `apply-encrypt` في خانة التأكيد.

## 7) النسخ الاحتياطي المشفّر

نسخة يومية من قاعدة Neon: `pg_dump` في أنبوب واحد مع `age` (مفتاح عام فقط)
إلى Bucket **خاص** (`docs/RESTORE.md`). الاحتفاظ 14 يومًا، و`AGE_SECRET_KEY`
(المفتاح الخاص) مش بيتحفظ في CI ولا في الريبو — ضياعه معناه إن النسخ غير
قابلة للاسترجاع. فيه تجربة استرجاع آلية (workflow) وسكربت محلي
(`scripts/backup_restore_drill.sh`) بيتحققوا من الأعداد وتوازن القيد المزدوج
في النسخة المسترجعة.

## 8) حدود النموذج الأمني

التشفير هنا يحمي **البيانات في حالة السكون**: نسخة قاعدة مسروقة، لقطة قرص،
أو وصول قراءة لقاعدة البيانات بدون المفتاح. لا يحمي من:

* سيرفر تطبيق مخترق (المفتاح موجود في بيئته)؛
* حساب مالك مسروق (البيانات تُعرض له عبر الـAPI)؛
* نسخة احتياطية غير مشفّرة (لهذا تأتي المرحلة التالية: نسخ مشفّرة بمفتاح age).

## 8) الخطوات التالية

1. نسخ احتياطي مشفّر بزوج مفاتيح age (المفتاح العام في السريّات، الخاص عند
   المالك أوفلاين) + تشغيل مجدول على GitHub Actions + دور قاعدة قراءة فقط.
2. المرحلة B (سطور المرتبات) ثم C (بيانات البنوك) — كل واحدة: dry-run، نسخة،
   ترحيل، تحقق، ثم تحديث هذا الملف.
