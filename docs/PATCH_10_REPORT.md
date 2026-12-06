# Patch 10 — admin panel fix + «حسابي» profile screen

Root cause confirmed: `b91195e` made `require_platform_admin` return **404** unless
`totp_enabled = true` and then demanded `X-TOTP-Code` on every `/admin/*` call,
while neither the Flutter app nor the web build had any 2FA UI. The owner could
never enable 2FA, so the panel was unreachable even for them.

## Server

| File | Change |
| --- | --- |
| `backend/app/auth/dependencies.py` | Gate returns structured errors instead of 404: `403 admin_2fa_setup_required`, `401 admin_2fa_code_required`, `401 admin_fresh_login_required`. Non-admins still get 404. Accepts `X-TOTP-Code` **or** `X-Admin-Session`. `get_current_user` now rejects tokens issued before `password_changed_at` / `sessions_revoked_at`. |
| `backend/app/auth/security.py` | Access tokens carry a `jti`; `create_admin_session_token` (15 min, bound to `sub` + access-token `jti`); `verify_admin_session_token`. |
| `backend/app/main.py` | `POST /admin/session` (code → 15-minute admin session), `PATCH /auth/profile`, `POST /auth/change-password`, `POST /auth/logout-all`, `GET /auth/me` now returns `created_at`. |
| `backend/app/models/company.py` | `User.password_changed_at`, `User.sessions_revoked_at`. |
| `backend/app/schema_upgrade.py` | Adds `email_verified_at`, `email_changed_at` (they were in the model but **missing** from the startup migration — every `users` query would have failed on production Postgres), plus the two new columns. |

Password policy: ≥ 8 chars, letter + digit, common-password list rejected, and the
new password may not equal the old one nor the account's email/phone. Five wrong
current passwords per 15 minutes → `429`. `ADMIN_REQUIRE_2FA` (default `1`):
setting it to `0` skips **only** the "2FA enabled" and code checks (every other
gate stays, a startup warning is logged). Temporary — remove next patch.

## Client (Flutter + rebuilt web assets)

* `api_client.dart`: `updateProfile`, `changePassword`, `logoutAll`, `setup2fa`,
  `enable2fa`, `disable2fa`, `openAdminSession` (token kept in memory only,
  `X-Admin-Session` on every admin call), `ApiException.code` / `serverMessage`.
* New `settings/account_screen.dart` — «حسابي»: editable display name, read-only
  email (with موثّق / غير موثّق pill) and phone, registration date, password
  change with show/hide + strength hint, 2FA row, «تسجيل الخروج من كل الأجهزة»,
  privacy note. Offline shows a cached name and blocks edits with «محتاج نت».
* New `settings/two_factor_screen.dart` — real setup: `otpauth_uri` QR
  (`qr_flutter`) + copyable secret + 6-digit confirmation; disable asks for the
  password.
* `admin_screen.dart` — asks for the 6-digit code once, stores the 15-minute
  session, opens the 2FA screen on `admin_2fa_setup_required`, re-prompts on
  session expiry.
* Entry points: user card in «المزيد» and in «الإعدادات», plus a «حسابي» row.
* Web assets rebuilt into `backend/app/static/web/` (new service-worker hash).

## First-time 2FA + admin panel

1. Log in with the platform-admin account (email must be in `PLATFORM_ADMIN_EMAILS`).
2. «المزيد» → «حسابي» → «الأمان» → «تفعيل المصادقة الثنائية» → scan the QR →
   enter the code → «تفعيل».
3. «المزيد» → «لوحة الإدارة» → enter a fresh 6-digit code → panel opens for 15
   minutes (re-enter the code afterwards).

## Tests

`backend/app/tests/test_patch10_admin_profile.py` — 14 tests using **real TOTP**
(codes generated from the secret, no `verify` monkeypatch): setup-required 403,
missing/wrong code 401, real code 200, admin session valid/bound/expired, stale
login 401, `ADMIN_REQUIRE_2FA=0`, profile validation, password policy/lockout,
old-token revocation, `logout-all`.

Full suite: **204 passed** (`pytest -q`). `flutter analyze`: no new errors (only
the pre-existing `MyApp` error in `test/widget_test.dart`).

## Patch 9 status

Done in this pass: install banner at the top of the main screens with a real
7-day «مش دلوقتي» snooze (localStorage), iOS Safari «شارك ← أضف إلى الشاشة
الرئيسية» sheet, manual instructions elsewhere, permanent hide once installed
(`appinstalled` / `display-mode: standalone` / persisted flag), Settings card
shows «التطبيق مثبّت ✓». Also committed the pending outbox-flush fix in
`sync_manager.dart` (real initial connectivity state + flush on a silent
reconnect).

Still **not** implemented: Patch 9 §1 (offline-first local database, `sync/pull`
cursors, idempotency keys, offline outbox writes). That is a separate, large
piece of work; the app still requires a connection for writes.
