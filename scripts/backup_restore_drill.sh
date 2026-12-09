#!/usr/bin/env bash
# تجربة استرجاع كاملة للنسخة المشفّرة — نفس مسار الـworkflow بالحرف:
#   pg_dump → age (مفتاح عام) → فك (مفتاح خاص) → pg_restore → مقارنة الأعداد.
#
# الاستخدام:
#   DATABASE_URL="postgresql://user:pass@host/db" scripts/backup_restore_drill.sh
#   AGE_PUBLIC_KEY=age1... AGE_SECRET_KEY=AGE-SECRET-KEY-... scripts/backup_restore_drill.sh
#
# محتاج age 1.3.0 أو أحدث (النسخ بتتشفر بمفتاح post-quantum age1pq1).
# نزّله من https://github.com/FiloSottile/age/releases — إصدار apt القديم مش بيفكها.
# لو `age` أو `pg_dump`/`pg_restore` مش متسطّبين: السكربت بيقول كده ويخرج 2.
# لو الاتنين AGE_* مش موجودين: السكربت بيولّد مفتاح مؤقت (تمرين على الدورة
# نفسها، مش على مفتاح الإنتاج) — النتيجة PASS مع ملاحظة أن المفتاح تجريبي.
#
# المتغيرات الاختيارية:
#   DRILL_DATABASE_URL — قاعدة الاسترجاع (افتراضي: قاعدة جديدة `darayby_drill`
#                        على نفس السيرفر اللي في DATABASE_URL).
#
# ممنوع طبع محتوى أي بيان — أعداد أسماء الجداول فقط.
set -euo pipefail

RETENTION_NOTE="(الاحتفاظ في الـworkflow: 14 يومًا)"
TABLES=(companies users accounts journal_entries journal_entry_lines customers
        suppliers products employees payroll_lines payroll_runs sales_invoices
        purchase_invoices bank_accounts)

die() { echo "✗ $*" >&2; exit "${2:-1}"; }

for tool in pg_dump pg_restore psql age; do
  command -v "$tool" >/dev/null 2>&1 || { echo "✗ أداة مفقودة: $tool — ثبّت postgresql-client وage 1.3.0+" >&2; exit 2; }
done

# age أقدم من 1.3.0 مش بيفك المفاتيح الهجينة (age1pq1) → الاسترجاع بيرجع فاضي/فشل.
age_ver="$(age --version 2>/dev/null | sed 's/^v//')"
if [ -z "$age_ver" ] || ! printf '1.3.0\n%s\n' "$age_ver" | sort -V -C 2>/dev/null; then
  echo "✗ إصدار age ($age_ver) قديم — الاسترجاع محتاج 1.3.0 أو أحدث." >&2
  echo "  نزّل الإصدار من https://github.com/FiloSottile/age/releases" >&2
  exit 2
fi
echo "• age $age_ver"
[ -n "${DATABASE_URL:-}" ] || { echo "✗ DATABASE_URL مطلوب" >&2; exit 2; }

workdir="$(mktemp -d)"
cleanup() { rm -rf "$workdir"; }
trap cleanup EXIT

temp_key=0
if [ -z "${AGE_PUBLIC_KEY:-}" ] || [ -z "${AGE_SECRET_KEY:-}" ]; then
  echo "• مفيش AGE_PUBLIC_KEY/AGE_SECRET_KEY — بنولّد زوج مفاتيح مؤقت للتمرين فقط."
  age-keygen --output "$workdir/key.txt" >"$workdir/key.txt.pub" 2>/dev/null
  AGE_PUBLIC_KEY="$(age-keygen -y "$workdir/key.txt")"
  AGE_SECRET_KEY="$workdir/key.txt"
  temp_key=1
else
  printf '%s' "$AGE_SECRET_KEY" > "$workdir/key.txt"
  chmod 600 "$workdir/key.txt"
  AGE_SECRET_KEY="$workdir/key.txt"
fi

echo "• 1/5 نسخ القاعدة وتشفيرها في نفس الأنبوب …"
pg_dump "$DATABASE_URL" --format=custom --no-owner --no-privileges --compress=9 \
  | age --encrypt --recipient "$AGE_PUBLIC_KEY" --output "$workdir/drill.dump.age"
[ -s "$workdir/drill.dump.age" ] || die "الملف المشفّر فاضي"
if grep -a -q "PostgreSQL database dump" "$workdir/drill.dump.age"; then
  die "الملف فيه نص pg_dump صريح — التشفير مش شغّال"
fi
sha256sum "$workdir/drill.dump.age" | awk '{print $1}' > "$workdir/drill.sha256"
echo "  الحجم: $(stat -c %s "$workdir/drill.dump.age") بايت (مشفّر) $RETENTION_NOTE"

echo "• 2/5 فك التشفير بالمفتاح الخاص …"
age --decrypt --identity "$AGE_SECRET_KEY" --output "$workdir/drill.dump" "$workdir/drill.dump.age"
[ -s "$workdir/drill.dump" ] || die "فك التشفير طلع ملفًا فاضيًا"

echo "• 3/5 إنشاء قاعدة استرجاع نظيفة …"
if [ -n "${DRILL_DATABASE_URL:-}" ]; then
  TARGET_URL="$DRILL_DATABASE_URL"
  psql "$TARGET_URL" -v ON_ERROR_STOP=1 -c "DROP SCHEMA IF EXISTS public CASCADE; CREATE SCHEMA public;" >/dev/null
else
  base="${DATABASE_URL%%\?*}"
  server="${base%/*}"
  admin_url="${ADMIN_DATABASE_URL:-$server/postgres}"
  TARGET_URL="$server/darayby_drill"
  psql "$admin_url" -v ON_ERROR_STOP=1 \
    -c "DROP DATABASE IF EXISTS darayby_drill;" \
    -c "CREATE DATABASE darayby_drill;" >/dev/null
fi

echo "• 4/5 pg_restore …"
pg_restore --no-owner --no-privileges --exit-on-error --dbname "$TARGET_URL" "$workdir/drill.dump"

echo "• 5/5 مقارنة الأعداد بين الأصل والمسترجَع:"
fail=0
for table in "${TABLES[@]}"; do
  src="$(psql "$DATABASE_URL" -tAc "SELECT count(*) FROM $table" 2>/dev/null || echo "-")"
  dst="$(psql "$TARGET_URL" -tAc "SELECT count(*) FROM $table" 2>/dev/null || echo "-")"
  if [ "$src" = "$dst" ] && [ "$src" != "-" ]; then
    printf "  ✓ %-22s %s\n" "$table" "$src"
  else
    printf "  ✗ %-22s الأصل=%s المسترجَع=%s\n" "$table" "$src" "$dst"
    fail=1
  fi
done

imbalance="$(psql "$TARGET_URL" -tAc \
  "SELECT COALESCE(sum(debit),0)-COALESCE(sum(credit),0) FROM journal_entry_lines" 2>/dev/null || echo "?")"
if awk -v v="$imbalance" 'BEGIN { exit (v == 0 ? 0 : 1) }'; then
  echo "  ✓ القيد المزدوج متوازن في النسخة المسترجعة"
else
  echo "  ✗ القيد المزدوج غير متوازن: $imbalance"
  fail=1
fi

[ "$temp_key" = "1" ] && echo "ملاحظة: المفتاح المستخدم مؤقت (تمرين)، مش مفتاح الإنتاج."
[ "$fail" = "0" ] || die "تجربة الاسترجاع فشلت"
echo "✓ PASS — النسخة المشفّرة اتفتحت واتسترجعت وبياناتها مطابقة."
