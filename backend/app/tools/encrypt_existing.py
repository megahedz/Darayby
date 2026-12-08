"""ترحيل تشفير البيانات الموجودة — أمر يدوي منفصل عن تشغيل السيرفر.

    python -m app.tools.encrypt_existing --list
    python -m app.tools.encrypt_existing --dry-run          # الافتراضي
    python -m app.tools.encrypt_existing --apply --phase ids
    python -m app.tools.encrypt_existing --verify-only --phase ids

قواعد صارمة:
  * لا يعمل أبدًا تلقائيًا مع الإقلاع — السيرفر بيقرأ النص القديم كما هو؛
  * يرفض التشغيل لو `APP_MASTER_KEY` ناقص أو غير صالح (32 بايت base64)؛
  * يرفض `--apply` لو لقى قيمًا مشفّرة بمفتاح تاني (key_id مختلف)؛
  * `--dry-run` بيطبع الأعداد فقط ولا يكتب أي حاجة؛
  * `--apply` بيشتغل على دفعات (commit لكل دفعة) وبعد كل دفعة يقرأ آخر صف
    من القاعدة ويفكّه ويقارنه بالقيمة الأصلية؛ أي اختلاف = توقف فوري؛
  * `--verify-only` بيفك كل الصفوف ويطبع عدد الفشل (ورقم كل صف فاشل).

كل القيم اللي بتتطبع أعداد وأسماء أعمدة — مفيش قيمة حساسة ولا مفتاح في اللوج.
"""
from __future__ import annotations

import argparse
import os
import sys

from app import crypto
from app.encrypted_fields import PHASE_ORDER, PHASES, all_fields, phase_fields

EXIT_REFUSED = 2
EXIT_VERIFY_FAILED = 3


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(
        prog="python -m app.tools.encrypt_existing",
        description="تشفير الحقول الحساسة الموجودة (يدوي، دفعات، مع تحقق).",
    )
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="خطة الأعمدة والأعداد فقط.")
    mode.add_argument("--dry-run", action="store_true", help="الافتراضي: أعداد بدون أي كتابة.")
    mode.add_argument("--apply", action="store_true", help="تنفيذ التشفير على دفعات.")
    mode.add_argument("--verify-only", action="store_true", help="فك كل الصفوف والتأكد.")
    p.add_argument("--phase", default="all",
                   choices=("all",) + tuple(PHASES) + ("salaries", "bank"),
                   help="المرحلة (افتراضي: كل المراحل المنفذة بالترتيب).")
    p.add_argument("--batch-size", type=int, default=500, help="عدد الصفوف في الدفعة.")
    p.add_argument("--database-url", default=None,
                   help="رابط القاعدة (افتراضي: DATABASE_URL).")
    p.add_argument("--allow-sqlite", action="store_true",
                   help="يسمح بـ--apply على SQLite (للتمرين على قاعدة تجريبية فقط).")
    p.add_argument("--yes", action="store_true", help="بدون سؤال تأكيد قبل --apply.")
    return p.parse_args(argv)


def _refuse(message: str) -> "NoReturn":  # noqa: F821
    print(f"✗ {message}", flush=True)
    raise SystemExit(EXIT_REFUSED)


def _fields(args: argparse.Namespace):
    if args.phase == "all":
        return list(all_fields())
    try:
        return list(phase_fields(args.phase))
    except KeyError as exc:
        _refuse(f"المرحلة «{args.phase}» لم تُنفّذ بعد: {exc.args[0]}")


def _masked_target(url: str) -> str:
    try:
        from sqlalchemy.engine import make_url

        u = make_url(url)
        host = (u.host or "local").split(".")[0]
        return f"{u.get_backend_name()}://{host}…/{u.database or ''}"
    except Exception:  # noqa: BLE001
        return "(قاعدة البيانات)"


def _check_key() -> str:
    try:
        return crypto.verify_master_key()
    except crypto.CryptoError as exc:
        _refuse(str(exc))


def _counts(conn, field) -> tuple[int, int, int]:
    from sqlalchemy import text

    total = conn.execute(text(f"SELECT COUNT(*) FROM {field.table}")).scalar_one()
    filled = conn.execute(
        text(f"SELECT COUNT(*) FROM {field.table} "
             f"WHERE {field.column} IS NOT NULL AND {field.column} <> ''")
    ).scalar_one()
    # CAST ضروري: عمود NUMERIC (مبالغ المرتبات قبل الترحيل) ما بيقبلش LIKE.
    encrypted = conn.execute(
        text(f"SELECT COUNT(*) FROM {field.table} "
             f"WHERE CAST({field.column} AS TEXT) LIKE 'enc:v1:%'")
    ).scalar_one()
    return int(total), int(filled), int(encrypted)


def _existing_key_ids(conn, fields) -> set[str]:
    from sqlalchemy import text

    kids: set[str] = set()
    for field in fields:
        try:
            rows = conn.execute(
                text(f"SELECT {field.column} FROM {field.table} "
                     f"WHERE CAST({field.column} AS TEXT) LIKE 'enc:v1:%' LIMIT 200")
            ).fetchall()
        except Exception:  # noqa: BLE001 — عمود/جدول مش موجود في بيئة قديمة
            continue
        for (value,) in rows:
            kid = crypto.encrypted_key_id(str(value))
            if kid:
                kids.add(kid)
    return kids


def _widen_columns(conn, fields) -> None:
    """Postgres: توسيع العمود إلى TEXT قبل تشفيره (ciphertext أطول من الأصل)."""
    from sqlalchemy import text

    for field in fields:
        conn.execute(
            text(
                f"ALTER TABLE {field.table} ALTER COLUMN {field.column} "
                f"TYPE TEXT USING {field.column}::text"
            )
        )


def _iter_batches(engine, field, batch_size: int):
    from sqlalchemy import text

    last = 0
    while True:
        with engine.connect() as conn:
            rows = conn.execute(
                text(
                    f"SELECT id, {field.column} FROM {field.table} "
                    f"WHERE id > :last AND {field.column} IS NOT NULL "
                    f"ORDER BY id LIMIT :n"
                ),
                {"last": last, "n": batch_size},
            ).fetchall()
        if not rows:
            return
        last = rows[-1][0]
        yield rows


def _apply_field(engine, field, batch_size: int) -> tuple[int, int]:
    from sqlalchemy import text

    written = skipped = 0
    for rows in _iter_batches(engine, field, batch_size):
        updates: list[tuple[int, str, str]] = []
        for row_id, raw in rows:
            original = "" if raw is None else str(raw)
            if original.strip() == "" or crypto.is_encrypted(original):
                skipped += 1
                continue
            updates.append((
                row_id,
                crypto.encrypt_value(original, table=field.table, column=field.column),
                original,
            ))
        if not updates:
            continue
        with engine.begin() as conn:
            for row_id, sealed, _original in updates:
                conn.execute(
                    text(f"UPDATE {field.table} SET {field.column} = :v WHERE id = :id"),
                    {"v": sealed, "id": row_id},
                )
        # تحقق فوري بعد الدفعة: نقرأ الصف الأخير من القاعدة ونفكّه ونقارنه.
        row_id, _sealed, original = updates[-1]
        with engine.connect() as conn:
            stored = conn.execute(
                text(f"SELECT {field.column} FROM {field.table} WHERE id = :id"),
                {"id": row_id},
            ).scalar_one()
        if crypto.decrypt_value(stored, table=field.table, column=field.column) != original:
            print(
                f"✗ فشل التحقق بعد الكتابة: {field.table}.{field.column} "
                f"صف id={row_id}. توقف التنفيذ — راجع النسخة الاحتياطية.",
                flush=True,
            )
            raise SystemExit(EXIT_VERIFY_FAILED)
        written += len(updates)
    return written, skipped


def _verify_field(conn, field) -> tuple[int, int, list[int]]:
    from sqlalchemy import text

    checked = failures = 0
    failed_ids: list[int] = []
    last = 0
    while True:
        rows = conn.execute(
            text(
                f"SELECT id, {field.column} FROM {field.table} "
                f"WHERE id > :last AND {field.column} IS NOT NULL "
                f"ORDER BY id LIMIT 500"
            ),
            {"last": last},
        ).fetchall()
        if not rows:
            break
        last = rows[-1][0]
        for row_id, raw in rows:
            value = "" if raw is None else str(raw)
            if value.strip() == "":
                continue
            checked += 1
            try:
                if not crypto.is_encrypted(value):
                    raise crypto.DecryptError("القيمة لسه نصًا صريحًا.")
                crypto.decrypt_value(value, table=field.table, column=field.column)
            except crypto.CryptoError:
                failures += 1
                if len(failed_ids) < 10:
                    failed_ids.append(int(row_id))
    return checked, failures, failed_ids


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    if args.database_url:
        os.environ["DATABASE_URL"] = args.database_url

    from app.models.base import IS_POSTGRES, engine, resolve_database_url

    fields = _fields(args)
    key_id = _check_key()
    target = _masked_target(resolve_database_url())

    print(f"• القاعدة: {target}")
    print(f"• المفتاح: APP_MASTER_KEY (key_id={key_id})")
    print()

    with engine.connect() as conn:
        plan = [(field, _counts(conn, field)) for field in fields]

    if args.list or args.dry_run or not (args.apply or args.verify_only):
        for field, (total, filled, encrypted) in plan:
            print(
                f"  [{field.table}.{field.column}] إجمالي {total} صف | "
                f"بقيمة {filled} | مشفّر بالفعل {encrypted} | "
                f"هيتشفّر {max(filled - encrypted, 0)}"
            )
        print()
        if args.list:
            print("(قراءة فقط — لم يتم تغيير أي شيء)")
            return 0
        print("✓ dry-run: لم يتم تغيير أي شيء. أضف --apply للتنفيذ.")
        return 0

    with engine.connect() as conn:
        other_kids = _existing_key_ids(conn, fields) - {key_id}
    if other_kids:
        _refuse(
            "فيه قيم مشفّرة بمفتاح مختلف "
            f"(key_id={', '.join(sorted(other_kids))}). "
            "الترحيل بمفتاح غير المفتاح الأصلي مش مسموح."
        )

    if args.verify_only:
        total_checked = total_failures = 0
        for field in fields:
            with engine.connect() as conn:
                checked, failures, failed_ids = _verify_field(conn, field)
            total_checked += checked
            total_failures += failures
            print(
                f"  [{field.table}.{field.column}] اتفحص {checked} | فشل {failures}"
                + (f" | ids: {failed_ids}" if failed_ids else "")
            )
        print()
        if total_failures:
            print(f"✗ فشل التحقق في {total_failures} قيمة من {total_checked}.")
            return EXIT_VERIFY_FAILED
        print(f"✓ كل القيم ({total_checked}) مشفّرة وبتتفك صح.")
        return 0

    # ---- apply ----
    if not IS_POSTGRES and not args.allow_sqlite:
        _refuse("الـ--apply على SQLite غير مسموح إلا مع --allow-sqlite (تمرين فقط).")
    if not args.yes:
        _refuse(
            "للتأكيد شغّل نفس الأمر مع --yes. "
            "المطلوب قبله: نسخة احتياطية كاملة + تجربة استرجاع على قاعدة تجريبية."
        )

    if IS_POSTGRES:
        with engine.begin() as conn:
            _widen_columns(conn, fields)

    total_written = total_skipped = 0
    for field in fields:
        written, skipped = _apply_field(engine, field, max(args.batch_size, 1))
        total_written += written
        total_skipped += skipped
        print(
            f"  [{field.table}.{field.column}] اتشفّر {written} | اتخطّى {skipped}",
            flush=True,
        )
    print()
    print("• فحص بعد التنفيذ (فك كل الصفوف):")
    failures_total = 0
    for field in fields:
        with engine.connect() as conn:
            checked, failures, failed_ids = _verify_field(conn, field)
        failures_total += failures
        print(
            f"  [{field.table}.{field.column}] اتفحص {checked} | فشل {failures}"
            + (f" | ids: {failed_ids}" if failed_ids else "")
        )
    print()
    if failures_total:
        print(f"✗ فشل {failures_total} قيمة بعد التنفيذ — استرجع النسخة الاحتياطية.")
        return EXIT_VERIFY_FAILED
    print(f"✓ تم. مشفّر {total_written} قيمة، متخطّى {total_skipped} (فاضي/مشفّر أصلًا).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
