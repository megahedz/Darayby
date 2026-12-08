# النسخ الاحتياطي المشفّر والاسترجاع

كل نسخة احتياطية من قاعدة Neon (PostgreSQL) بتتنسخ يوميًا، تتشفّر بـ[age](https://age-encryption.org)
بمفتاح **عام فقط**، وتروح **Bucket خاص** — مش GitHub Artifacts، لأن الريبو
عام وأي حساب GitHub يقدر ينزّل الـartifacts.

## 1) إيه اللي بيحصل يوميًا

Workflow: `.github/workflows/backup.yml` — الساعة **03:00 UTC** كل يوم
(+ تشغيل يدوي من Actions).

```
pg_dump "$DATABASE_URL" --format=custom --no-owner --no-privileges --compress=9 \
  | age --encrypt --recipient "$AGE_PUBLIC_KEY" --output darayby-<UTC>.dump.age
```

* **الجرد والتصدير في نفس الأنبوب** — مفيش لحظة يكون الملف على القرص غير مشفّر.
* صيغة `custom` بتسمح باسترجاع انتقائي (`pg_restore -t table`) واسترجاع
  البيانات فقط (`--data-only`) لو الجدول موجود.
* بيتحفظ كمان ملف `<file>.sha256` بجانب النسخة.
* **الاحتفاظ: 14 يومًا** — خطوة `Prune backups older than 14 days` بتمسح أي
  كائن أقدم من `RETENTION_DAYS` من نفس الـprefix `db/`.
* المسار في الـbucket: `db/YYYY/MM/DD/darayby-<UTC>.dump.age`.

## 2) السريين المطلوبة (Settings → Secrets and variables → Actions)

| السر | إيه هو |
|---|---|
| `DATABASE_URL` | رابط Neon (يفضّل مستخدم/دور مخصص للنسخ الاحتياطي، قراءة فقط) |
| `AGE_PUBLIC_KEY` | `age1...` — المفتاح **العام** فقط |
| `BACKUP_S3_ENDPOINT` | مثال Cloudflare R2: `https://<account>.cloudflarestorage.com` |
| `BACKUP_S3_BUCKET` | Bucket **خاص** (مفيش public access، مفيش custom domain) |
| `BACKUP_S3_ACCESS_KEY_ID` / `BACKUP_S3_SECRET_ACCESS_KEY` | مفتاح وصول محدود على الـbucket ده بس (Object Read & Write) |
| `BACKUP_S3_REGION` | اختياري (`auto` لـR2) |
| `AGE_SECRET_KEY` | **اختياري** — مفتاح age الخاص لتجربة الاسترجاع الآلية بس |

> ⚠️ **مفتاح age الخاص مش بيروح أي CI في التشغيل العادي.** يتحفظ في مدير
> كلمات مرور المالك + نسخة ورقية في مكان مقفول. **ضياعه = النسخ غير قابلة
> للاسترجاع نهائيًا** (مفيش backdoor، وده المقصود).

توليد الزوج:

```bash
age-keygen -o age-key.txt        # الملف فيه المفتاح الخاص
age-keygen -y age-key.txt        # ده المفتاح العام → AGE_PUBLIC_KEY
```

## 3) تجربة الاسترجاع (Drill)

### آليًا من GitHub Actions

Actions → **Encrypted daily database backup** → Run workflow → فعّل
`restore_drill`. الـjob التاني بينزّل **أحدث** نسخة، يفكّها بـ`AGE_SECRET_KEY`،
يستعيدها في Postgres 17 مؤقت جوه الـrunner، ويقارن:

* أعداد الصفوف في الجداول الأساسية،
* توازن القيد المزدوج (`sum(debit) - sum(credit) = 0`).

أي اختلاف = الـjob يفشل. لازم `AGE_SECRET_KEY` يكون متسجّل، وإلا الـjob
بيوضّح إنه ناقص ويفشل (مش بيدّي نجاح كاذب).

### محليًا / على أي جهاز فيه `psql` و`age`

```bash
DATABASE_URL="postgresql://..." scripts/backup_restore_drill.sh
```

السكربت بيعمل الدورة كاملة (نسخ → تشفير → فك → استرجاع في قاعدة `darayby_drill`
→ مقارنة أعداد → توازن القيد). لو `AGE_PUBLIC_KEY`/`AGE_SECRET_KEY` مش مضبوطين
بيولّد مفتاح مؤقت للتمرين فقط. على قاعدة الإنتاج استخدم `DRILL_DATABASE_URL`
لقاعدة استرجاع منفصلة، **وما تعملش `DROP` على قاعدة الإنتاج**.

## 4) استرجاع حقيقي بعد كارثة (خطوة بخطوة)

1. **متعملش كتابة على القاعدة الحالية.** لو التطبيق شغّال، وقّفه مؤقتًا
   (Render → Suspend) عشان ما تخلطش بيانات جديدة مع نسخة قديمة.
2. نزّل أحدث نسخة وملف الـsha256 من الـbucket:
   ```bash
   aws s3 cp s3://$BACKUP_S3_BUCKET/db/2026/12/08/darayby-20261208T030000Z.dump.age . \
     --endpoint-url "$BACKUP_S3_ENDPOINT"
   sha256sum -c darayby-20261208T030000Z.dump.age.sha256
   ```
3. فك التشفير (على جهازك، مش في CI):
   ```bash
   age --decrypt --identity age-key.txt \
       --output latest.dump darayby-20261208T030000Z.dump.age
   ```
4. أنشئ قاعدة/فرع جديد في Neon (مش فوق القاعدة الحالية)، واسترجع فيها:
   ```bash
   pg_restore --no-owner --no-privileges --exit-on-error \
     --dbname "$NEW_DATABASE_URL" latest.dump
   ```
5. **تحقق قبل التحويل:**
   ```sql
   SELECT count(*) FROM companies;
   SELECT COALESCE(sum(debit),0)-COALESCE(sum(credit),0) FROM journal_entry_lines;  -- لازم 0
   SELECT count(*) FROM payroll_lines;
   ```
   وكمان شغّل `python -m app.tools.encrypt_existing --verify-only` لو الحقول
   المشفّرة موجودة (بيرجّع 0 = كل القيم بتتفك بالمفتاح الحالي).
6. حوّل `DATABASE_URL` في Render للقاعدة الجديدة، شغّل التطبيق، وسجّل دخول
   وافتح شاشة فواتير + كشف مرتبات + تقرير ميزان.
7. بعد ما تتأكد، احتفظ بالقاعدة القديمة كقراءة فقط لـ24–48 ساعة أو لحد ما
   تتطمّن، وبعدين امسحها.

### استرجاع انتقائي (جدول واحد أو بيانات بس)

```bash
# جدول واحد في قاعدة موجودة (لازم يكون فاضي أو هتتصادم المفاتيح)
pg_restore --no-owner --data-only --table=customers --dbname "$TARGET" latest.dump
```

## 5) حدود معروفة

* النسخة بتشمل القاعدة فقط — **مش** ملفات المرفقات لو مخزّنة خارج Neon.
* مفيش PITR (Neon بيدعمه في الخطط المدفوعة) — أقصى فقد ممكن = يوم واحد (RPO).
* مفيش نسخة غير مشفّرة في أي مكان، ولا مفتاح خاص في أي سجل/CI.
* الـworkflow بيفشل بوضوح لو أي سر ناقص — ما بينجحش بصمت.
