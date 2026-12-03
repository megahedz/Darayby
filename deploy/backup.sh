#!/usr/bin/env bash
# ضرايبي — نسخة احتياطية لقاعدة PostgreSQL (VPS).
# الاستخدام: ./backup.sh   (أو cron: 0 3 * * * /opt/darayby/deploy/backup.sh)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
# تحميل .env
set -a; [ -f .env ] && . ./.env; set +a

BACKUP_DIR="${BACKUP_DIR:-/backups}"
mkdir -p "$BACKUP_DIR"
STAMP="$(date +%Y%m%d_%H%M%S)"
FILE="$BACKUP_DIR/darayby_${STAMP}.sql.gz"

# pg_dump من داخل حاوية db
docker compose exec -T db pg_dump -U "${POSTGRES_USER:-darayby}" -d "${POSTGRES_DB:-darayby}" \
  | gzip > "$FILE"

echo "backup written: $FILE ($(du -h "$FILE" | cut -f1))"

# احتفظ بآخر 14 نسخة فقط
ls -1t "$BACKUP_DIR"/darayby_*.sql.gz 2>/dev/null | tail -n +15 | xargs -r rm -f
echo "retention: keeping last 14 backups"