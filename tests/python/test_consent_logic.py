"""Which GUI action asks before it starts: gui/consent_logic.py (issues #86, #88).

The window's wiring is bound in test_read_only_preview.py; this file binds
the decision itself, and the client method the window reads the user
settings through.
"""

import itertools
import json
from pathlib import Path

import pytest

from backend.core.settings_schema import USER_DEFAULTS, USER_SCHEMA
from gui import audit_actions, backend_client, consent_logic
from gui.backend_client import BackendClient

REPO_ROOT = Path(__file__).resolve().parents[2]

READ_ONLY = ("quick_audit", "full_audit", "process_check", "aide_check", "compliance_scan")

# The actions that change the machine (issue #86).
CHANGING = ("apply_fix", "apply_all_fixes", "apply_all_safe_fixes",
            "restore_backup", "system_settings")


def _every_user_settings():
    """Every combination of the user settings' values: both values of each
    bool, both ends of each int range, each choice; then no values at all,
    and settings that could not be read."""
    domains = []
    for key, spec in USER_SCHEMA.items():
        if spec["type"] == "bool":
            values = [True, False]
        elif spec["type"] == "int":
            values = [spec["min"], spec["max"]]
        elif "choices" in spec:
            values = list(spec["choices"])
        else:
            values = [USER_DEFAULTS[key]]
        domains.append([(key, value) for value in values])
    return [dict(combo) for combo in itertools.product(*domains)] + [{}, None]


def test_the_combinations_cover_the_preview_setting_both_ways():
    values = {s.get("consent.preview_readonly") for s in _every_user_settings() if s}
    assert values == {True, False}
    assert len(_every_user_settings()) > 2 ** 3


@pytest.mark.parametrize("action", CHANGING)
def test_no_value_of_any_setting_removes_the_consent_of_a_changing_action(action):
    for values in _every_user_settings():
        assert consent_logic.asks_first(action, values) is True, values


def test_only_the_five_read_only_actions_may_start_without_asking():
    assert set(consent_logic.READ_ONLY) == set(READ_ONLY)
    assert set(CHANGING).isdisjoint(consent_logic.READ_ONLY)
    assert consent_logic.asks_first("an_action_added_later", {"consent.preview_readonly": False})


@pytest.mark.parametrize("action", READ_ONLY)
def test_a_read_only_action_asks_first_unless_the_preview_is_switched_off(action):
    assert USER_DEFAULTS["consent.preview_readonly"] is True
    assert consent_logic.asks_first(action, dict(USER_DEFAULTS)) is True
    assert consent_logic.asks_first(action, {**USER_DEFAULTS, "consent.preview_readonly": True}) is True
    assert consent_logic.asks_first(action, {**USER_DEFAULTS, "consent.preview_readonly": False}) is False
    # Settings that could not be read, or hold no value: the default, on.
    assert consent_logic.asks_first(action, None) is True
    assert consent_logic.asks_first(action, {}) is True
    # Only False switches it off, not a value the store would refuse.
    assert consent_logic.asks_first(action, {"consent.preview_readonly": 0}) is True
    assert consent_logic.asks_first(action, {"consent.preview_readonly": "no"}) is True


def test_the_preview_of_an_audit_says_what_runs_with_which_profile():
    quick = consent_logic.read_only_preview("quick_audit", "server")
    assert "provision-security.sh audit --quick" in quick
    assert "the profile server" in quick
    assert "chkrootkit is left out" in quick
    full = consent_logic.read_only_preview("full_audit", "minimal")
    assert "provision-security.sh audit as root" in full
    assert "--quick" not in full
    assert "chkrootkit" in full and "120 seconds" in full
    assert "the profile minimal" in full
    for text in (quick, full):
        assert "installs jq first if it is missing" in text


@pytest.mark.parametrize("action, says", [
    ("process_check", "verify-processes.sh"),
    ("aide_check", "aide --check"),
    ("compliance_scan", "compliance-scan.sh"),
])
def test_the_preview_of_a_check_names_its_script_and_that_it_changes_nothing(action, says):
    text = consent_logic.read_only_preview(action, "desktop")
    assert says in text
    assert "It changes nothing" in text
    assert "{profile}" not in text


@pytest.mark.parametrize("action", READ_ONLY)
def test_every_preview_asks_and_says_how_to_switch_it_off(action):
    text = consent_logic.read_only_preview(action, "desktop")
    assert "Run it now?" in text
    assert "authentication" in text
    assert '"Preview before read-only actions"' in text
    assert "Actions that change the system always ask." in text


def test_the_audit_previews_are_titled_as_their_buttons():
    assert consent_logic.READ_ONLY["quick_audit"].title == audit_actions.QUICK.label
    assert consent_logic.READ_ONLY["full_audit"].title == audit_actions.FULL.label


def test_the_wiki_says_which_actions_the_setting_covers_and_which_it_never_does():
    text = (REPO_ROOT / "docs" / "wiki" / "GUI-Dashboard-(Qt).md").read_text(encoding="utf-8")
    row = next(line for line in text.splitlines()
               if line.startswith("| Preview before read-only actions |"))
    for action in consent_logic.READ_ONLY.values():
        assert action.title in row
    assert "start at once" in row
    page = " ".join(text.split())
    assert "is read at each click" in page
    assert ("always show what they change and ask, whatever any setting says" in page)


# --- the client reads the user settings at each call --------------------------

def test_the_client_reads_the_user_settings_anew_at_each_call(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    client = BackendClient()
    assert client.user_settings() == USER_DEFAULTS
    path = tmp_path / ".config" / "linux-setup" / "settings.json"
    path.parent.mkdir(parents=True)
    path.write_text(json.dumps({"consent.preview_readonly": False}), encoding="utf-8")
    assert client.user_settings()["consent.preview_readonly"] is False
    path.write_text(json.dumps({"consent.preview_readonly": True}), encoding="utf-8")
    assert client.user_settings()["consent.preview_readonly"] is True


def test_the_client_gives_none_when_the_user_settings_cannot_be_read(monkeypatch):
    def no_home():
        raise RuntimeError("Could not determine home directory.")

    monkeypatch.setattr(backend_client, "user_store", no_home)
    assert BackendClient().user_settings() is None
    # The preview then keeps to its default and asks.
    assert consent_logic.asks_first("quick_audit", BackendClient().user_settings()) is True
