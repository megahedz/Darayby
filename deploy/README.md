# ضرايبي — استضافة ذاتية على VPS (مجانية للتجربة، ثم شراء host)

هذا المجلد يحتوي كل ما يلزم لتشغيل الـ backend + PostgreSQL + TLS على
خادم Linux (Hetzner CX11 ~$4.5/شهر، DigitalOcean $6/شهر، إلخ).

## 1. إعداد الخادم (مرة واحدة)
```bash
# Ubuntu 22.04/24.04
sudo apt update && sudo apt install -y docker.io docker-compose-v2 git
sudo systemctl enable --now docker
sudo usermod -aG docker $USER   # ثم أعد تسجيل الدخول
```

## 2. جلب الكود
```bash
git clone https://github.com/megahedz/hesabatak.git /opt/darayby
cd /opt/darayby/deploy
cp .env.example .env
# عبّئ .env: POSTGRES_PASSWORD، HESABATAK_SECRET_KEY (طويل عشوائي)،
# ALLOWED_ORIGINS إن لزم.
```

## 3. تشغيل
```bash
docker compose up -d --build
docker compose logs -f backend   # راقب "[startup] schema upgraded:"
```

## 4. DNS + TLS
- أنشئ سجل A: `darayby.example.com -> IP الخادم`.
- في `Caddyfile` استبدل `darayby.example.com` بنطاقك.
- Caddy يجلب شهادة Let's Encrypt تلقائيًا.

## 5. نسخ احتياطي (يومي)
```bash
chmod +x backup.sh
# cron: 0 3 * * * /opt/darayby/deploy/backup.sh >> /var/log/darayby-backup.log 2>&1
```

## 6. الاستعادة
```bash
gunzip -c /backups/darayby_YYYYMMDD_HHMMSS.sql.gz \
  | docker compose exec -T db psql -U darayby -d darayby
```

## 7. الترحيل من Render/Neon (إن وُجدت بيانات)
```bash
# على جهازك (أو Render shell):
pg_dump "$NEON_DATABASE_URL" -Fc -f darayby.dump
# نسخ darayby.dump إلى الخادم، ثم:
pg_restore -h 127.0.0.1 -U darayby -d darayby --clean --if-exists darayby.dump
```

## 8. تحديث
```bash
cd /opt/darayby && git pull && cd deploy && docker compose up -d --build
```

## ملاحظات
- HESABATAK_REQUIRE_POSTGRES=1 (مضبوط في compose) → السيرفر يرفض الإقلاع على SQLite.
- Web Service (واجهة Flutter web) يمكن تقديمها من GitHub Pages (موجود في workflow)
  أو من نفس النطاق via HESABATAK_WEB_DIR (انسخ build/web إلى backend/app/static/web).
- keep-alive workflow (.github/workflows/keep-alive.yml) يوقظ Render المجاني؛
  على VPS لا حاجة له (الخدمة دائمة).
- 750 ساعة/شهر Render free = خدمة واحدة 24/7. على VPS لا such limit.