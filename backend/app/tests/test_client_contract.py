"""اختبار تعاقدي: شكل الطلبات في التطبيق (api_client.dart) مقابل السيرفر.

الحاجة اللي بيمنعها: endpoint بيستقبل `Body(...)` واحد بدون `embed=True`
(يعني السيرفر مستني نص خام) والتطبيق بيبعت `{"code": ...}` — فبيرجع 422
والزر بيفشل دايمًا من غير ما حد ياخد باله.

المصدرين:
  * `mobile/lib/core/api_client.dart` — بيتحلّل نصيًا: كل نداء `_postJson`
    أو `_requestJson` (جسم JSON) و`_post` (parameters في الـquery string زي
    ما `sendQueued` بتعمل فعلًا) مع مفاتيح الخريطة الحرفية.
  * `app.openapi()` — الـschema الفعلي: هل المسار موجود؟ هل الـbody object
    ولا نص خام؟ إيه الحقول المطلوبة؟ وإيه الـquery parameters المتاحة؟

النداءات اللي بتستخدم `http.post` مباشرة (refresh/logout/admin session/
restore) بتتقارن في `MANUAL_CALLS` تحت.
"""
from __future__ import annotations

import re
from pathlib import Path

import pytest

from app.main import app

MOBILE_CORE = Path(__file__).resolve().parents[3] / "mobile" / "lib" / "core"
CLIENT_FILE = MOBILE_CORE / "api_client.dart"
SESSION_FILE = MOBILE_CORE / "session.dart"
SYNC_FILE = MOBILE_CORE / "sync_manager.dart"

# (method, path, keys, kind) — kind: "json" object أو "form" أو "raw"
MANUAL_CALLS: list[tuple[str, str, set[str], str]] = [
    # _refreshAccessToken — jsonEncode({'refresh_token': refresh})
    ("POST", "/auth/refresh", {"refresh_token"}, "json"),
    # openAdminSession — jsonEncode({'code': code})
    ("POST", "/admin/session", {"code"}, "json"),
    # login — OAuth2PasswordRequestForm (form مش JSON)
    ("POST", "/auth/login", {"username", "password"}, "form"),
    # session.dart logout — jsonEncode({'refresh_token': refresh})
    ("POST", "/auth/logout", {"refresh_token"}, "json"),
]


# ------------------------------------------------------------------ parsing
def _strip_comment_lines(text: str) -> str:
    """Blank out `//` and `///` comment text so examples inside comments are
    not mistaken for real calls (positions/lengths stay the same)."""
    out = []
    for line in text.splitlines(keepends=True):
        idx = line.find("//")
        if idx != -1:
            out.append(line[:idx] + " " * (len(line) - idx - 1) + "\n")
        else:
            out.append(line)
    return "".join(out)


def _balanced(text: str, open_index: int, open_ch: str, close_ch: str) -> tuple[str, int]:
    depth, i, quote = 0, open_index, None
    while i < len(text):
        ch = text[i]
        if quote:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                quote = None
        elif ch in "'\"":
            quote = ch
        elif ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return text[open_index + 1:i], i
        i += 1
    raise AssertionError("unbalanced brackets in api_client.dart")


def _first_path_literal(args: str) -> tuple[str, int] | None:
    """أول نص حرفي بيبدأ بـ '/' + مكان نهايته داخل args."""
    i, quote, start = 0, None, 0
    while i < len(args):
        ch = args[i]
        if quote:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                literal = args[start:i]
                if literal.startswith("/"):
                    return literal, i + 1
                quote = None
        elif ch in "'\"":
            quote = ch
            start = i + 1
        i += 1
    return None


def _literal_keys(body: str) -> set[str]:
    """مفاتيح الخريطة في المستوى الأعلى فقط (يتجاهل الخرائط المتداخلة)."""
    keys: set[str] = set()
    depth, i, quote, start = 0, 0, None, 0
    while i < len(body):
        ch = body[i]
        if quote:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                if depth == 0:
                    j = i + 1
                    while j < len(body) and body[j] in " \t\r\n":
                        j += 1
                    if j < len(body) and body[j] == ":":
                        keys.add(body[start:i])
                quote = None
            i += 1
            continue
        if ch in "'\"":
            quote, start = ch, i + 1
        elif ch in "{[(":
            depth += 1
        elif ch in "}])":
            depth -= 1
        i += 1
    return keys


def _dart_calls(source: str) -> list[dict]:
    """كل نداء helper حرفي: method + path + keys + kind."""
    source = _strip_comment_lines(source)
    calls: list[dict] = []
    pattern = re.compile(r"(?<![\w.])(_requestJson|_postJson|_post)\(")
    for match in pattern.finditer(source):
        name = match.group(1)
        args, _ = _balanced(source, match.end() - 1, "(", ")")
        found = _first_path_literal(args)
        if found is None:
            continue  # مسار متغيّر — مش قابل للفحص
        path, path_end = found
        rest = args[path_end:]

        method = "POST"
        if name == "_requestJson":
            m = re.match(r"\s*,\s*'([A-Z]+)'", args)
            if m is None:
                continue
            method = m.group(1)

        keys: set[str] = set()
        brace = None
        i, quote = 0, None
        while i < len(rest):
            ch = rest[i]
            if quote:
                if ch == "\\":
                    i += 2
                    continue
                if ch == quote:
                    quote = None
            elif ch in "'\"":
                quote = ch
            elif ch == "{":
                brace = i
                break
            i += 1
        if brace is not None:
            inner, _ = _balanced(rest, brace, "{", "}")
            keys = _literal_keys(inner)

        kind = "json" if name in ("_postJson", "_requestJson") else "query"
        calls.append({"method": method, "path": path, "keys": keys, "kind": kind})
    return calls


def _segments(path: str) -> tuple[str, ...]:
    """مسار كسلسلة مقاطع، وكل parameter (سيرفر `{x}` أو Dart `$x`) = `{}`.

    المقارنة مقطع بمقطع: `$kind` في التطبيق بيطابق `sales-invoices` في
    السيرفر، لأن قيمته ثابتة في الـendpoint نفسه.
    """
    path = path.split("?", 1)[0]
    path = re.sub(r"\$\{[^}]*\}|\$[A-Za-z_]\w*", "{}", path)
    path = re.sub(r"\{[^}]+\}", "{}", path)
    return tuple(seg for seg in path.strip("/").split("/") if seg)


def _resolve(schema: dict) -> dict:
    while "$ref" in schema:
        name = schema["$ref"].rsplit("/", 1)[-1]
        schema = app.openapi()["components"]["schemas"][name]
    return schema


@pytest.fixture(scope="module")
def operations() -> list[dict]:
    ops: list[dict] = []
    for path, item in app.openapi()["paths"].items():
        for method, op in item.items():
            if method.lower() in ("get", "post", "patch", "put", "delete"):
                ops.append({"method": method.upper(),
                            "segments": _segments(path), "op": op})
    return ops


def _find(operations: list[dict], method: str, path: str) -> dict | None:
    wanted = _segments(path)
    for entry in operations:
        if entry["method"] != method or len(entry["segments"]) != len(wanted):
            continue
        if all(a == b or "{}" in (a, b)
               for a, b in zip(entry["segments"], wanted)):
            return entry["op"]
    return None


def _request_schema(op: dict) -> dict | None:
    body = op.get("requestBody") or {}
    return (body.get("content") or {}).get("application/json", {}).get("schema")


def _query_params(op: dict) -> set[str]:
    return {
        p["name"] for p in op.get("parameters", [])
        if p.get("in") == "query"
    }


def _check(op: dict, keys: set[str], kind: str, where: str) -> list[str]:
    errors: list[str] = []
    if kind == "json":
        schema = _request_schema(op)
        if schema is None:
            if keys:
                errors.append(f"{where}: التطبيق بيبعت JSON {sorted(keys)} والسيرفر ما بيستقبلش body.")
            return errors
        schema = _resolve(schema)
        props = schema.get("properties")
        if props is None:
            # object حر (dict/object = Body(...)) → أي مفاتيح مقبولة
            if (schema.get("type") in (None, "object")
                    or schema.get("additionalProperties")):
                return errors
            errors.append(
                f"{where}: السيرفر مستني {schema.get('type')} خام (Body بدون embed)، "
                f"والتطبيق بيبعت object بمفاتيح {sorted(keys)} — ده بالظبط سبب 422."
            )
            return errors
        unknown = keys - set(props)
        if unknown:
            errors.append(f"{where}: مفاتيح مش موجودة في السيرفر: {sorted(unknown)}")
        missing = set(schema.get("required", [])) - keys
        if missing:
            errors.append(f"{where}: مفاتيح مطلوبة ناقصة في التطبيق: {sorted(missing)}")
        return errors

    if kind == "query":
        allowed = _query_params(op)
        if not allowed and _request_schema(op) is not None:
            errors.append(
                f"{where}: التطبيق بيبعت {sorted(keys)} كـquery والسيرفر مستنيها في الـbody."
            )
            return errors
        unknown = keys - allowed
        if unknown:
            errors.append(
                f"{where}: parameters مش معروفة للسيرفر: {sorted(unknown)} "
                f"(المتاح: {sorted(allowed)})"
            )
        return errors

    # form-urlencoded
    content = ((op.get("requestBody") or {}).get("content") or {})
    if "application/x-www-form-urlencoded" not in content and not keys:
        errors.append(f"{where}: السيرفر ما بيستقبلش form.")
    return errors


def test_dart_client_exists():
    assert CLIENT_FILE.is_file(), (
        f"ملف التطبيق مش موجود: {CLIENT_FILE} — الاختبار التعاقدي محتاج الريبو كامل."
    )
    assert SESSION_FILE.is_file() and SYNC_FILE.is_file()


def test_client_calls_match_server_contract(operations):
    calls = _dart_calls(CLIENT_FILE.read_text(encoding="utf-8"))
    assert len(calls) >= 20, f"التحليل لقى {len(calls)} نداء بس — شكل الملف اتغيّر؟"

    errors: list[str] = []
    for call in calls:
        op = _find(operations, call["method"], call["path"])
        where = f"{call['method']} {call['path']}"
        if op is None:
            errors.append(f"{where}: المسار مش موجود في السيرفر.")
            continue
        errors.extend(_check(op, call["keys"], call["kind"], where))

    assert not errors, "اختلاف تعاقدي بين التطبيق والسيرفر:\n" + "\n".join(errors)


def test_single_body_fields_are_embedded(operations):
    """أي endpoint بياخد body object لازم يكون object فعلًا مش scalar.

    ده الفحص الجذري لخطأ 2FA: `str = Body(...)` من غير embed بيطلع schema
    نوعه string، وأي عميل بيبعت object بياخد 422.
    """
    bad = []
    for entry in operations:
        op = entry["op"]
        schema = _request_schema(op)
        if schema is None:
            continue
        schema = _resolve(schema)
        if schema.get("type") not in (None, "object") and schema.get("properties") is None:
            bad.append(f"{entry['method']} /{'/'.join(entry['segments'])} → {schema.get('type')}")
    assert not bad, "endpoints بتستقبل body خام بدل object:\n" + "\n".join(bad)


def test_2fa_endpoints_accept_object_bodies(operations):
    """حرس مباشر للخطأ المُبلَّغ عنه: enable/disable لازم يقبلوا object."""
    expected = {"/auth/2fa/enable": {"code"}, "/auth/2fa/disable": {"password"}}
    for path, keys in expected.items():
        op = _find(operations, "POST", path)
        assert op is not None, f"{path}: المسار مش موجود"
        schema = _resolve(_request_schema(op))
        assert schema.get("type") == "object", f"{path}: لازم Body(..., embed=True)"
        assert set(schema["properties"]) == keys, f"{path}: حقول غير متوقعة"


def test_app_logout_revokes_the_refresh_token_on_the_server():
    """الخروج لازم يلغي عائلة الـ refresh token عند السيرفر — مش محليًا بس.

    session.dart بيبعت الطلب، ولو الشبكة فشلت بيخزّن الطلب المعلّق،
    وSyncManager بيحاول تاني عند عودة الاتصال.
    """
    session = SESSION_FILE.read_text(encoding="utf-8")
    assert "/auth/logout" in session, "session.dart مش بيبعت POST /auth/logout"
    assert "_kPendingLogout" in session, "مفيش تخزين لطلب إلغاء معلّق"
    assert "retryPendingLogout" in session
    sync = SYNC_FILE.read_text(encoding="utf-8")
    assert "retryPendingLogout" in sync, (
        "SyncManager مش بيبعت طلب الخروج المعلّق عند أول اتصال"
    )


def test_manual_calls_match_server_contract(operations):
    errors: list[str] = []
    for method, path, keys, kind in MANUAL_CALLS:
        op = _find(operations, method, path)
        where = f"{method} {path}"
        if op is None:
            errors.append(f"{where}: المسار مش موجود في السيرفر.")
            continue
        errors.extend(_check(op, keys, kind, where))
    assert not errors, "اختلاف تعاقدي في النداءات المباشرة:\n" + "\n".join(errors)
