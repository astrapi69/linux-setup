"""mail.recipient is empty or one e-mail address.

The address ends up in /etc/linux-setup/security.env, a file root shells
source (etc/cron.daily/chkrootkit.sh). The rule: ASCII letters, digits, ".",
"_", "+" and "-" before exactly one "@" (the first a letter or digit, no
empty part between dots), then a domain of labels of ASCII letters, digits
and "-" (not first or last) joined by single dots; at most 64 characters
before the "@" and 254 in all (RFC 5321 section 4.5.3.1). The settings store
refuses any other value, whichever store the caller uses, so SetSettings
and `linux-setup config set` refuse it with the error they use for a bad
value; apply_system_setting writes no other value into security.env; and a
stored value that does not pass is read as empty.
"""

import asyncio
import json
import subprocess
import sys
from pathlib import Path

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import services as backend
from backend import linux_setupd
from backend.storage import settings

REPO_ROOT = Path(__file__).resolve().parents[2]

LONGEST = "a" * 64 + "@" + "b" * 63 + "." + "c" * 63 + "." + "d" * 61
TOO_LONG = "a" * 64 + "@" + "b" * 63 + "." + "c" * 63 + "." + "d" * 62

ADDRESSES = [
    "a@b.c",
    "root@localhost",
    "first.last+tag@sub.example.org",
    "x_y-z@mail-host.example.org",
    "A1@EXAMPLE.ORG",
    LONGEST,
]

NOT_ADDRESSES = {
    "a double quote": 'a"b@example.org',
    "a single quote": "a'b@example.org",
    "a newline": "a@example.org\nX=1",
    "a command substitution": "$(true)@example.org",
    "a backtick": "`true`@example.org",
    "a semicolon": "a;b@example.org",
    "a backslash": "a\\b@example.org",
    "a space": "a b@example.org",
    "a tab": "a\tb@example.org",
    "two @": "a@b@example.org",
    "no @": "example.org",
    "a leading dash": "-a@example.org",
    "a leading dot": ".a@example.org",
    "two dots in a row": "a..b@example.org",
    "an empty local part": "@example.org",
    "an empty domain": "a@",
    "a domain label that starts with a dash": "a@-example.org",
    "a trailing dot": "a@example.org.",
    "non-ASCII": "\u00e4@example.org",
    "a local part of 65 characters": "a" * 65 + "@example.org",
    "255 characters": TOO_LONG,
}


def test_the_length_cases_are_at_the_limits():
    assert len(LONGEST) == 254
    assert len(TOO_LONG) == 255
    assert len(NOT_ADDRESSES["a local part of 65 characters"].split("@")[0]) == 65


# --- the settings store ---------------------------------------------------


@pytest.fixture
def system_store(tmp_path):
    return settings.SettingsStore(tmp_path / "sys.json", settings.SYSTEM_SCHEMA)


@pytest.mark.parametrize("value", ["", *ADDRESSES])
def test_the_store_takes_an_empty_recipient_or_one_address(system_store, value):
    system_store.set("mail.recipient", value)
    assert system_store.get("mail.recipient") == value


@pytest.mark.parametrize("case", list(NOT_ADDRESSES))
def test_the_store_refuses_a_recipient_that_is_not_an_address(system_store, case):
    with pytest.raises(ValueError, match="mail.recipient must be empty or one e-mail address"):
        system_store.set("mail.recipient", NOT_ADDRESSES[case])
    assert system_store.get("mail.recipient") == ""


@pytest.mark.parametrize("case", list(NOT_ADDRESSES))
def test_a_stored_recipient_that_is_not_an_address_is_read_as_empty(tmp_path, case):
    path = tmp_path / "sys.json"
    path.write_text(
        json.dumps({"mail.recipient": NOT_ADDRESSES[case], "updates.auto": False}),
        encoding="utf-8",
    )
    store = settings.SettingsStore(path, settings.SYSTEM_SCHEMA)
    assert store.get("mail.recipient") == ""
    assert store.get("updates.auto") is False


# --- SetSettings ----------------------------------------------------------


@pytest.fixture
def daemon(monkeypatch, system_store):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(settings, "system_store", lambda: system_store)
    applied = []
    monkeypatch.setattr(linux_setupd, "apply_system_setting", lambda k, v: applied.append((k, v)))
    return linux_setupd.LinuxSetupService(bus=None), applied


@pytest.mark.parametrize("case", list(NOT_ADDRESSES))
def test_set_settings_refuses_a_recipient_that_is_not_an_address(daemon, system_store, case):
    svc, applied = daemon

    async def run():
        return await svc.SetSettings.__wrapped__(
            svc, "mail.recipient", json.dumps(NOT_ADDRESSES[case]))

    with pytest.raises(DBusError) as exc:
        asyncio.run(run())
    assert "InvalidArgs" in exc.value.type
    assert "must be empty or one e-mail address" in exc.value.text
    assert applied == []
    assert not system_store.path.exists()


# --- linux-setup config set -----------------------------------------------


def _cli(monkeypatch, argv, store):
    from backend import linux_setup_cli as cli

    monkeypatch.setattr(settings, "user_store", lambda: store)
    monkeypatch.setattr(sys, "argv", ["linux-setup"] + argv)
    try:
        cli.main()
    except SystemExit as exc:
        return exc.code or 0
    return 0


def test_config_set_of_the_user_store_knows_no_mail_recipient(tmp_path, monkeypatch, capsys):
    store = settings.SettingsStore(tmp_path / "user.json", settings.USER_SCHEMA)
    assert _cli(monkeypatch, ["config", "set", "mail.recipient", "a@b.c"], store) == 2
    assert "Unknown setting: mail.recipient" in capsys.readouterr().err


# argparse reads a value with a leading dash as an option and ends with a
# usage error before the store is asked, so that case is left out here.
CLI_CASES = [case for case in NOT_ADDRESSES if case != "a leading dash"]


@pytest.mark.parametrize("case", CLI_CASES)
def test_config_set_refuses_a_recipient_that_is_not_an_address(tmp_path, monkeypatch, capsys, case):
    # config set works on the store settings.user_store gives it; a store
    # with the system schema holds mail.recipient.
    store = settings.SettingsStore(tmp_path / "sys.json", settings.SYSTEM_SCHEMA)
    code = _cli(monkeypatch, ["config", "set", "mail.recipient", NOT_ADDRESSES[case]], store)
    assert code == 2
    assert "mail.recipient must be empty or one e-mail address" in capsys.readouterr().err
    assert store.get("mail.recipient") == ""
    assert not store.path.exists()


# --- apply_system_setting -------------------------------------------------


@pytest.fixture
def env_file(tmp_path, monkeypatch):
    path = tmp_path / "security.env"
    path.write_text('EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="old@example.org"\n', encoding="utf-8")
    monkeypatch.setenv("LS_SECURITY_ENV", str(path))
    # A change may back up the file first: never into the system's backup
    # directory from a test.
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path / "backups"))
    return path


@pytest.mark.parametrize("value", ["", *ADDRESSES])
def test_apply_writes_an_empty_recipient_or_one_address_as_plain_data(env_file, value):
    backend.apply_system_setting("mail.recipient", value)
    assert env_file.read_text(encoding="utf-8") == f'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="{value}"\n'
    sourced = subprocess.run(
        ["sh", "-c", '. "$1" && printf "%s" "$CHKROOTKIT_MAIL_TO"', "_", str(env_file)],
        capture_output=True, text=True, check=True,
    )
    assert sourced.stdout == value


@pytest.mark.parametrize("case", list(NOT_ADDRESSES))
def test_apply_writes_no_recipient_that_is_not_an_address(env_file, case):
    before = env_file.read_text(encoding="utf-8")
    with pytest.raises(ValueError, match="mail.recipient must be empty or one e-mail address"):
        backend.apply_system_setting("mail.recipient", NOT_ADDRESSES[case])
    assert env_file.read_text(encoding="utf-8") == before


# --- the rule, once per language ------------------------------------------


@pytest.mark.parametrize("value", ADDRESSES)
def test_is_mail_address_takes_one_address(value):
    assert settings.is_mail_address(value)


@pytest.mark.parametrize("value", ["", None, 1, *NOT_ADDRESSES.values()])
def test_is_mail_address_refuses_everything_else(value):
    assert not settings.is_mail_address(value)


@pytest.mark.parametrize("value", ["", *ADDRESSES, *NOT_ADDRESSES.values()])
def test_the_shell_rule_agrees_with_the_python_rule(value):
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && is_mail_address "$2"', "_",
         str(REPO_ROOT / "scripts" / "common.sh"), value],
        capture_output=True, text=True,
    )
    assert proc.returncode == (0 if settings.is_mail_address(value) else 1), proc.stderr
