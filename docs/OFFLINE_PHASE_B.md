# الأوفلاين — المرحلة B (بداية منفّذة)

## 1) الوضع قبل المرحلة B

* **Phase A (سيرفر):** كل كتابة بتدخل «stream» بمؤشر `change_seq` لكل شركة،
  و`GET /companies/{id}/sync/pull?cursor=` بيرجّع الصفحات + `has_more` +
  `next_cursor`، مع الأطفال المتداخلين والـtombstones (`deleted_at`/`cancelled`).
* **العميل الحالي:** كاش آخر حمولة لكل شاشة (LocalStore `cache`) + طابور
  كتابات أوفلاين بيترفع FIFO لما الشبكة ترجع. يعني الشاشات بتفتح أوفلاين
  بآخر بيانات، لكن مفيش قاعدة محلية للصفوف ولا مزامنة تفاضلية.

## 2) اللي اتنفّذ في الـcommit ده

| الملف | الدور |
|---|---|
| `mobile/lib/core/offline_rows.dart` | `SyncPage` (تحليل رد السيرفر)، `RowSink` (عقد التخزين)، `OfflineSync` (حلقة الصفحات والمؤشر) |
| `mobile/lib/core/local_store_io.dart` | جدولان جديدان في SQLite: `sync_rows(entity,row_id,payload)` و`sync_meta(key,value)` — مع `onUpgrade` من v1 |
| `mobile/lib/core/local_store_web.dart` | نفس العقد على `localStorage` (`darayby.rows.*` / `darayby.meta.*`) |
| `mobile/lib/core/api_client.dart` | `syncPull(companyId, cursor, limit)` بدون كاش محلي |
| `mobile/lib/core/sync_manager.dart` | `refresh({full})` + `isSyncing`/`lastSyncAt`، وبتتندّه تلقائيًا أول ما الشبكة تكون موجودة |
| `mobile/test/offline_phase_b_test.dart` | 8 اختبارات: تحليل الصفحات، الأطفال، الـtombstones، التكملة من المؤشر، إعادة التنزيل الكامل، فشل الكتابة (المؤشر ما بيتقدّمش)، حماية `has_more` اللانهائي |

### الضمانات

1. **مفيش صفحة بتضيع:** المؤشر بيتحفظ **بعد** كتابة صفحته. لو التخزين فشل،
   الصفحة تعاد كاملة في المحاولة الجاية.
2. **الحذف بيوصل كـtombstone** (صف فيه `deleted_at`/`status=cancelled`) —
   مفيش hard delete في السيرفر أصلًا، فالعميل بيشيل الصف من القوائم المعروضة
   بدل ما يمسحه من القاعدة المحلية.
3. **الكاش القديم ما اتكسرش:** `cache` و`sync_queue` زي ما هما؛ القاعدة
   الجديدة إضافة (DB version 2 مع ترقية آمنة).

## 3) اللي لسه في المرحلة B (الخطوة الجاية)

* **Repositories لكل شاشة** تقرأ من `LocalStore.readRows(entity)` كبديل
  مباشر للـAPI لما تكون أوفلاين (الشاشات دلوقتي بتقرأ الكاش).
* **الكتابة أوفلاين للفواتير/السندات:** الطابور الحالي بيرفع عمليات بدون id؛
  المطلوب outbox بمعرّفات مؤقتة وربط الرد بالصف المحلي.
* **حل التعارض:** السيرفر هو الحقيقة؛ آخر كتابة ناجحة تكسب، والصف بيتحدّث من
  الدلتا. محتاج عرض «اتحدّث من جهاز تاني» لو الصف اتغيّر بعد آخر مزامنة.
* **SW/app shell:** المتصفح بيستخدم `flutter_service_worker.js` المولّد مع
  البناء؛ محتاج سياسة تحديث صريحة (cache-first للأصول، network-first للـAPI)
  بدل الاعتماد على الافتراضي.
* **مزامنة عند تغيير الشركة:** `refresh(full: true)` موجودة وجاهزة للنداء من
  شاشة تبديل الشركة.
