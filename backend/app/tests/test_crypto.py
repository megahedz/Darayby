"""وحدات التشفير: المفتاح، الصيغة، AAD، النص القديم، المفتاح الغلط."""
import base64

import pytest

from app import crypto


@pytest.fixture(autouse=True)
def _fresh_keys(monkeypatch):
    monkeypatch.setenv("APP_MASTER_KEY", crypto.generate_master_key())
    crypto._derive.cache_clear()
    yield
    crypto._derive.cache_clear()


def test_parse_master_key_accepts_base64url_without_padding():
    raw = base64.urlsafe_b64encode(b"x" * 32).decode().rstrip("=")
    assert crypto.parse_master_key(raw) == b"x" * 32


def test_parse_master_key_rejects_missing_and_wrong_length():
    with pytest.raises(crypto.CryptoKeyMissing):
        crypto.parse_master_key("")
    with pytest.raises(crypto.CryptoKeyMissing):
        crypto.parse_master_key(None)
    with pytest.raises(crypto.CryptoKeyInvalid):
        crypto.parse_master_key(base64.urlsafe_b64encode(b"short").decode())
    with pytest.raises(crypto.CryptoKeyInvalid):
        crypto.parse_master_key("not base64 !!")


def test_generate_master_key_is_32_bytes():
    key = crypto.parse_master_key(crypto.generate_master_key())
    assert len(key) == 32


def test_round_trip_and_envelope_shape():
    plain = "29001011234567"
    sealed = crypto.encrypt_value(plain, table="employees", column="national_id")
    assert sealed.startswith("enc:v1:")
    assert plain not in sealed
    assert crypto.is_encrypted(sealed)
    assert crypto.decrypt_value(sealed, table="employees", column="national_id") == plain


def test_ciphertext_is_randomised_but_same_key_id():
    a = crypto.encrypt_value("123", table="employees", column="national_id")
    b = crypto.encrypt_value("123", table="employees", column="national_id")
    assert a != b
    assert crypto.encrypted_key_id(a) == crypto.encrypted_key_id(b) == crypto.key_fingerprint()


def test_aad_binds_value_to_its_column():
    sealed = crypto.encrypt_value("123", table="employees", column="national_id")
    with pytest.raises(crypto.DecryptError):
        crypto.decrypt_value(sealed, table="employees", column="passport_no")


def test_wrong_key_is_detected_before_decrypt():
    sealed = crypto.encrypt_value("123", table="employees", column="national_id")
    old = crypto.key_fingerprint()
    import os

    os.environ["APP_MASTER_KEY"] = crypto.generate_master_key()
    crypto._derive.cache_clear()
    assert crypto.key_fingerprint() != old
    with pytest.raises(crypto.DecryptError):
        crypto.decrypt_value(sealed, table="employees", column="national_id")


def test_legacy_plaintext_passes_through():
    assert crypto.decrypt_value("29001011234567", table="employees", column="national_id") == "29001011234567"
    assert crypto.decrypt_value(None, table="employees", column="national_id") is None


def test_empty_values_stay_empty():
    assert crypto.encrypt_value("", table="employees", column="national_id") == ""
    assert crypto.encrypt_value(None, table="employees", column="national_id") is None


def test_missing_key_refuses_encryption(monkeypatch):
    monkeypatch.delenv("APP_MASTER_KEY")
    crypto._derive.cache_clear()
    with pytest.raises(crypto.CryptoKeyMissing):
        crypto.encrypt_value("123", table="employees", column="national_id")
    with pytest.raises(crypto.CryptoKeyMissing):
        crypto.decrypt_value("enc:v1:deadbeef:AAAA", table="employees", column="national_id")


def test_subkeys_are_distinct():
    assert crypto.field_key() != crypto.backup_key() != crypto.blind_index_key()
    crypto.blind_index_key()  # مشتقة من نفس المفتاح بدون أخطاء
    assert crypto.blind_index("123") == crypto.blind_index("123")
    assert crypto.blind_index("123") != crypto.blind_index("124")
