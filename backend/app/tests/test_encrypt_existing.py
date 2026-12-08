"""أداة ترحيل التشفير: dry-run بدون كتابة، دفعات، تحقق، رفض المفتاح الغلط.

الأداة بتتشغّل كعملية منفصلة (زي ما هتتشغّل على الإنتاج/من الـworkflow) على
قاعدة SQLite مؤقتة، فمفيش أي تداخل مع قاعدة الاختبارات.
"""
import base64
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

BACKEND = Path(__file__).resolve().parents[2]
KEY = base64.urlsafe_b64encode(b"encrypt-tool-test-key-32-bytes!!").decode()
OTHER_KEY = base64.urlsafe_b64encode(b"a-completely-different-32-bytes!").decode()

# (table, column, value) — كل حقول المرحلة A
SEED = [
    ("employees", "national_id", "29001011234567"),
    ("employees", "passport_no", "A12345678"),
    ("employees", "new_passport_no", "B87654321"),
    ("employees", "insurance_no", "INS-001"),
    ("employees", "work_permit_no", "WP-9"),
    ("employees", "phone", "01000000000"),
    ("customers", "national_id_or_passport", "29001019876543"),
    ("suppliers", "national_id_or_passport", "P-4455"),
    ("wht_deductions", "payee_national_id", "29001015555555"),
]


def _env(db_path: Path, key: str | None = KEY) -> dict:
    env = os.environ.copy()
    env["DATABASE_URL"] = f"sqlite:///{db_path}"
    env["HESABATAK_ALLOW_DEV_SECRET"] = "1"
    env.pop("APP_MASTER_KEY", None)
    if key is not None:
        env["APP_MASTER_KEY"] = key
    return env


def _dummy(column_type: str):
    t = column_type.upper()
    if "INT" in t or "BOOL" in t:
        return 0
    if "DATE" in t and "TIME" in t:
        return "2024-01-01 00:00:00"
    if "DATE" in t:
        return "2024-01-01"
    if "NUMERIC" in t or "REAL" in t or "FLOAT" in t:
        return 0
    return "x"


def _seed(db_path: Path) -> None:
    code = (
        "from app.models.base import engine\n"
        "from app.models import Base\n"
        "Base.metadata.create_all(engine)\n"
    )
    subprocess.run([sys.executable, "-c", code], cwd=BACKEND,
                   env=_env(db_path, key=None), check=True,
                   capture_output=True, text=True)

    con = sqlite3.connect(db_path)
    try:
        for table in ("employees", "customers", "suppliers", "wht_deductions"):
            info = con.execute(f"PRAGMA table_info({table})").fetchall()
            values = {}
            for _cid, name, ctype, notnull, default, pk in info:
                if pk:
                    continue
                if notnull and default is None:
                    values[name] = _dummy(ctype)
            con.execute(
                f"INSERT INTO {table} ({', '.join(values)}) "
                f"VALUES ({', '.join('?' for _ in values)})",
                list(values.values()),
            )
        # نكتب القيم القديمة نصًا صريحًا (زي القاعدة قبل الترحيل).
        for table, column, value in SEED:
            con.execute(f"UPDATE {table} SET {column} = ?", (value,))
        con.commit()
    finally:
        con.close()


def _run(db_path: Path, *args: str, key: str | None = KEY):
    return subprocess.run(
        [sys.executable, "-m", "app.tools.encrypt_existing", *args],
        cwd=BACKEND, env=_env(db_path, key), capture_output=True, text=True,
    )


def _values(db_path: Path) -> dict[tuple[str, str], str]:
    con = sqlite3.connect(db_path)
    try:
        return {
            (table, column): con.execute(f"SELECT {column} FROM {table}").fetchone()[0]
            for table, column, _value in SEED
        }
    finally:
        con.close()


@pytest.fixture()
def db(tmp_path):
    path = tmp_path / "migrate.db"
    _seed(path)
    return path


def test_dry_run_changes_nothing(db):
    result = _run(db, "--dry-run", "--phase", "ids")
    assert result.returncode == 0, result.stderr
    assert "dry-run" in result.stdout
    for (table, column), value in _values(db).items():
        assert not value.startswith("enc:v1:"), f"{table}.{column} اتغيّر في dry-run"


def test_apply_encrypts_and_verify_passes(db, monkeypatch):
    result = _run(db, "--apply", "--yes", "--allow-sqlite", "--phase", "ids")
    assert result.returncode == 0, result.stdout + result.stderr

    monkeypatch.setenv("APP_MASTER_KEY", KEY)
    from app import crypto

    crypto._derive.cache_clear()
    expected = {(t, c): v for t, c, v in SEED}
    for (table, column), stored in _values(db).items():
        assert stored.startswith("enc:v1:"), f"{table}.{column} لسه نصًا صريحًا"
        assert expected[(table, column)] not in stored
        assert crypto.decrypt_value(stored, table=table, column=column) == expected[(table, column)]

    verify = _run(db, "--verify-only", "--phase", "ids")
    assert verify.returncode == 0, verify.stdout + verify.stderr
    assert "فشل 0" in verify.stdout


def test_apply_is_idempotent(db):
    assert _run(db, "--apply", "--yes", "--allow-sqlite").returncode == 0
    before = _values(db)
    second = _run(db, "--apply", "--yes", "--allow-sqlite")
    assert second.returncode == 0, second.stdout + second.stderr
    assert _values(db) == before
    assert "اتشفّر 0" in second.stdout


def test_refuses_without_key(db):
    result = _run(db, "--dry-run", key=None)
    assert result.returncode == 2
    assert "APP_MASTER_KEY" in result.stdout
    for value in _values(db).values():
        assert not value.startswith("enc:v1:")


def test_refuses_wrong_key_when_ciphertext_exists(db):
    assert _run(db, "--apply", "--yes", "--allow-sqlite").returncode == 0
    result = _run(db, "--apply", "--yes", "--allow-sqlite", key=OTHER_KEY)
    assert result.returncode == 2
    assert "مفتاح مختلف" in result.stdout


def test_apply_requires_explicit_confirmation(db):
    result = _run(db, "--apply", "--allow-sqlite")
    assert result.returncode == 2
    assert "--yes" in result.stdout
    for value in _values(db).values():
        assert not value.startswith("enc:v1:")


# ---------------------------------------------------- المرحلة B و C
SALARY_SEED = [
    ("employee_salary_components", "amount", "5000.00"),
    ("payroll_lines", "gross", "6000.00"),
    ("payroll_lines", "tax", "120.50"),
    ("payroll_lines", "net_pay", "5000.00"),
    ("payroll_lines", "breakdown", '{"tax": "120.50"}'),
    ("payroll_line_items", "amount", "1000.00"),
]
BANK_SEED = [
    ("employees", "bank_account", "EG380019000500000000263180002"),
    ("suppliers", "bank_details", "بنك مصر — 100200300"),
    ("bank_accounts", "account_number", "100200300"),
    ("bank_accounts", "iban", "EG380019000500000000263"),
]


def _insert_row(con, table: str, overrides: dict) -> None:
    info = con.execute(f"PRAGMA table_info({table})").fetchall()
    values = {}
    for cid, name, ctype, notnull, default, pk in info:
        if pk:
            continue
        if name in overrides:
            values[name] = overrides[name]
        elif notnull and default is None:
            values[name] = _dummy(ctype)
    con.execute(
        f"INSERT INTO {table} ({', '.join(values)}) "
        f"VALUES ({', '.join('?' for _ in values)})",
        list(values.values()),
    )


def _seed_phases_bc(db_path: Path) -> None:
    con = sqlite3.connect(db_path)
    try:
        _insert_row(con, "payroll_lines", {"run_id": 1, "employee_id": 1})
        _insert_row(con, "payroll_line_items", {"line_id": 1})
        _insert_row(con, "employee_salary_components", {"employee_id": 1})
        _insert_row(con, "bank_accounts", {"name": "بنك مصر"})
        for table, column, value in SALARY_SEED + BANK_SEED:
            con.execute(f"UPDATE {table} SET {column} = ?", (value,))
        con.commit()
    finally:
        con.close()


def _bc_values(db_path: Path) -> dict[tuple[str, str], str]:
    con = sqlite3.connect(db_path)
    try:
        return {
            (table, column): con.execute(
                f"SELECT {column} FROM {table} ORDER BY id DESC LIMIT 1").fetchone()[0]
            for table, column, _value in SALARY_SEED + BANK_SEED
        }
    finally:
        con.close()


def test_phase_b_and_c_dry_run_lists_fields_without_writing(db):
    _seed_phases_bc(db)
    for phase, marker in (("salaries", "payroll_lines.gross"),
                          ("bank", "bank_accounts.iban")):
        result = _run(db, "--dry-run", "--phase", phase)
        assert result.returncode == 0, result.stdout + result.stderr
        assert marker in result.stdout
    for value in _bc_values(db).values():
        assert not str(value).startswith("enc:v1:")


def test_phase_b_apply_encrypts_payroll_amounts_and_verifies(db, monkeypatch):
    _seed_phases_bc(db)
    result = _run(db, "--apply", "--yes", "--allow-sqlite", "--phase", "salaries")
    assert result.returncode == 0, result.stdout + result.stderr

    monkeypatch.setenv("APP_MASTER_KEY", KEY)
    from app import crypto

    crypto._derive.cache_clear()
    expected = {(t, c): v for t, c, v in SALARY_SEED}
    values = _bc_values(db)
    for key, value in expected.items():
        stored = values[key]
        assert str(stored).startswith("enc:v1:"), f"{key[0]}.{key[1]} لسه صريحًا"
        assert stored != value
        assert crypto.decrypt_value(stored, table=key[0], column=key[1]) == value
    # بيانات البنك (Phase C) ما اتلمستش في ترحيل المرتبات.
    assert not str(values[("bank_accounts", "iban")]).startswith("enc:v1:")

    verify = _run(db, "--verify-only", "--phase", "salaries")
    assert verify.returncode == 0, verify.stdout + verify.stderr
    assert "فشل 0" in verify.stdout


def test_phase_c_apply_encrypts_bank_data(db, monkeypatch):
    _seed_phases_bc(db)
    result = _run(db, "--apply", "--yes", "--allow-sqlite", "--phase", "bank")
    assert result.returncode == 0, result.stdout + result.stderr

    monkeypatch.setenv("APP_MASTER_KEY", KEY)
    from app import crypto

    crypto._derive.cache_clear()
    values = _bc_values(db)
    for table, column, value in BANK_SEED:
        stored = values[(table, column)]
        assert str(stored).startswith("enc:v1:"), f"{table}.{column} لسه صريحًا"
        assert crypto.decrypt_value(stored, table=table, column=column) == value
    assert not str(values[("payroll_lines", "gross")]).startswith("enc:v1:")


def test_apply_all_covers_ids_salaries_and_bank(db):
    _seed_phases_bc(db)
    assert _run(db, "--apply", "--yes", "--allow-sqlite").returncode == 0
    for key, value in _values(db).items():
        assert str(value).startswith("enc:v1:"), f"{key[0]}.{key[1]} لسه صريحًا"
    for key, value in _bc_values(db).items():
        assert str(value).startswith("enc:v1:"), f"{key[0]}.{key[1]} لسه صريحًا"
    verify = _run(db, "--verify-only")
    assert verify.returncode == 0, verify.stdout + verify.stderr
    assert "فشل 0" in verify.stdout


def test_verify_only_reports_plaintext_rows(db):
    result = _run(db, "--verify-only", "--phase", "ids")
    assert result.returncode == 3
    assert "فشل" in result.stdout
