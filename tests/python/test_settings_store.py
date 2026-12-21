"""Tests for issue #88: settings store with schema validation.

User-level settings live in ~/.config/linux-setup/settings.json (no root);
system-level settings in /etc/linux-setup/settings.json (changed via the
daemon with polkit + consent). Unknown keys and invalid values are
rejected; a corrupt file falls back to defaults.
"""

import json
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import settings  # noqa: E402


@pytest.fixture
def store(tmp_path):
    return settings.SettingsStore(tmp_path / "settings.json", settings.USER_SCHEMA)


def test_defaults_are_returned_for_a_fresh_store(store):
    values = store.load()
    assert values["profile.default"] == "desktop"
    assert values["consent.preview_readonly"] is True
    assert values["gui.refresh_interval_sec"] > 0


def test_set_get_roundtrip_persists(store):
    store.set("profile.default", "server")
    store.save()
    fresh = settings.SettingsStore(store.path, settings.USER_SCHEMA)
    assert fresh.get("profile.default") == "server"


def test_unknown_keys_are_rejected(store):
    with pytest.raises(KeyError):
        store.set("does.not.exist", 1)


def test_type_validation(store):
    with pytest.raises(ValueError):
        store.set("consent.preview_readonly", "yes")
    with pytest.raises(ValueError):
        store.set("gui.refresh_interval_sec", "fast")


def test_enum_validation(store):
    with pytest.raises(ValueError):
        store.set("profile.default", "mainframe")
    store.set("profile.default", "minimal")
    assert store.get("profile.default") == "minimal"


def test_range_validation(store):
    with pytest.raises(ValueError):
        store.set("gui.refresh_interval_sec", 0)
    with pytest.raises(ValueError):
        store.set("gui.refresh_interval_sec", 100000)


def test_corrupt_file_falls_back_to_defaults(store):
    store.path.write_text("{not json", encoding="utf-8")
    values = store.load()
    assert values["profile.default"] == "desktop"


def test_system_schema_covers_the_configurable_system_options():
    for key in (
        "updates.auto",
        "timer.schedule",
        "mail.recipient",
        "process.allowlist",
        "listeners.expected",
    ):
        assert key in settings.SYSTEM_SCHEMA


def test_system_list_validation(tmp_path):
    s = settings.SettingsStore(tmp_path / "sys.json", settings.SYSTEM_SCHEMA)
    s.set("process.allowlist", ["/home/user/bin/tool", "my-dev-server"])
    assert s.get("process.allowlist") == ["/home/user/bin/tool", "my-dev-server"]
    with pytest.raises(ValueError):
        s.set("process.allowlist", "not-a-list")
    with pytest.raises(ValueError):
        s.set("process.allowlist", [123])


def test_root_consent_setting_cannot_be_disabled(tmp_path):
    """Root changes ALWAYS require preview + consent (issue #86/#88):
    there is no setting that turns it off."""
    assert "consent.root_changes" not in settings.USER_SCHEMA
    assert "consent.root_changes" not in settings.SYSTEM_SCHEMA
