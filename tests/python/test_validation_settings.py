"""A setting's value is checked by backend/validation (issue #146).

The schemas are backend/core/settings_schema.py. The check accepts and
rejects exactly what the settings store accepted and rejected before the
move, with the same messages: the store raises them, and the daemon
(SetSettings) and the CLI (config set) pass them on.
"""

import pytest

from backend import services
from backend.core import settings_schema
from backend.storage import settings
from backend.validation import settings as mail_rule
from backend.validation.settings import setting_problems

USER = settings_schema.USER_SCHEMA
SYSTEM = settings_schema.SYSTEM_SCHEMA


@pytest.mark.parametrize("schema, key, value, message", [
    (USER, "consent.preview_readonly", True, None),
    (USER, "consent.preview_readonly", "yes", "consent.preview_readonly must be a bool"),
    (USER, "consent.preview_readonly", 1, "consent.preview_readonly must be a bool"),
    (USER, "gui.refresh_interval_sec", 5, None),
    (USER, "gui.refresh_interval_sec", 3600, None),
    (USER, "gui.refresh_interval_sec", 4, "gui.refresh_interval_sec must be >= 5"),
    (USER, "gui.refresh_interval_sec", 3601, "gui.refresh_interval_sec must be <= 3600"),
    (USER, "gui.refresh_interval_sec", True, "gui.refresh_interval_sec must be an int"),
    (USER, "gui.refresh_interval_sec", 60.0, "gui.refresh_interval_sec must be an int"),
    (USER, "gui.refresh_interval_sec", "fast", "gui.refresh_interval_sec must be an int"),
    (USER, "profile.default", "minimal", None),
    (USER, "profile.default", "mainframe",
     "profile.default must be one of ['desktop', 'server', 'minimal']"),
    (USER, "profile.default", 1, "profile.default must be a string"),
    (USER, "does.not.exist", 1, "Unknown setting: does.not.exist"),
    (USER, "updates.auto", True, "Unknown setting: updates.auto"),
    (SYSTEM, "updates.auto", False, None),
    (SYSTEM, "mail.recipient", "", None),
    (SYSTEM, "mail.recipient", "admin@example.org", None),
    (SYSTEM, "mail.recipient", "admin@example.org; reboot",
     "mail.recipient must be empty or one e-mail address"),
    (SYSTEM, "mail.recipient", "a@b.c, d@e.f",
     "mail.recipient must be empty or one e-mail address"),
    (SYSTEM, "mail.recipient", 1, "mail.recipient must be a string"),
    (SYSTEM, "timer.schedule", "weekly-sun-03:00", None),
    (SYSTEM, "timer.schedule", "hourly",
     "timer.schedule must be one of ['daily-07:00', 'weekly-sun-03:00']"),
    (SYSTEM, "process.allowlist", [], None),
    (SYSTEM, "process.allowlist", ["sshd", "/usr/sbin/cron"], None),
    (SYSTEM, "process.allowlist", "sshd", "process.allowlist must be a list of strings"),
    (SYSTEM, "listeners.expected", ["22", 22], "listeners.expected must be a list of strings"),
    ({"x": {"type": "float"}}, "x", 1.0, "Unsupported schema type for x: float"),
])
def test_the_check_accepts_and_rejects_as_the_store_did(schema, key, value, message):
    problems = setting_problems(key, value, schema)
    if message is None:
        assert problems == []
    else:
        assert [(p.path, p.reason) for p in problems] == [(key, message)]


def test_the_store_raises_the_checks_message(tmp_path):
    store = settings.SettingsStore(tmp_path / "settings.json", settings.USER_SCHEMA)
    with pytest.raises(KeyError) as unknown:
        store.set("does.not.exist", 1)
    assert unknown.value.args == ("Unknown setting: does.not.exist",)
    with pytest.raises(ValueError) as invalid:
        store.set("gui.refresh_interval_sec", 4)
    assert invalid.value.args == ("gui.refresh_interval_sec must be >= 5",)


def test_the_store_uses_the_schemas_and_defaults_of_backend_core():
    assert settings.USER_SCHEMA is settings_schema.USER_SCHEMA
    assert settings.SYSTEM_SCHEMA is settings_schema.SYSTEM_SCHEMA
    assert settings.USER_DEFAULTS is settings_schema.USER_DEFAULTS
    assert settings.SYSTEM_DEFAULTS is settings_schema.SYSTEM_DEFAULTS


def test_the_mail_address_rule_the_backend_uses_is_the_checks():
    # The services write the recipient through is_mail_address and
    # MAIL_ADDRESS_ERROR (apply_system_setting), and the store module keeps
    # both names; all are the check's own.
    assert services.is_mail_address is mail_rule.is_mail_address
    assert services.MAIL_ADDRESS_ERROR is mail_rule.MAIL_ADDRESS_ERROR
    assert settings.is_mail_address is mail_rule.is_mail_address
    assert settings.MAIL_ADDRESS_ERROR is mail_rule.MAIL_ADDRESS_ERROR
