"""The fix action through the backend (run_provision, as the CLI and the
daemon call it): which arguments reach provision-security.sh, and what the
caller learns about the outcome.

provision-security.sh is replaced by a stand-in that records its arguments
and writes the run JSON a test asks for, in the shape the script writes it
(json_add stores fix_applied as the string "true" or "false"). The real
script runs in tests/bats/fix_through_backend.bats.
"""

import json
import os
import pwd
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_backend as backend  # noqa: E402

RUN_JSON_NAME = "provision-security_2026-01-01_000000.json"

STAND_IN = """#!/usr/bin/env bash
printf '%s\\n' "$@" > "$LS_TEST_ARGV_FILE"
if [ -n "${LS_TEST_RUN_JSON:-}" ]; then
  printf '%s' "$LS_TEST_RUN_JSON" > "$LS_TEST_LOG_DIR/$LS_TEST_RUN_JSON_NAME"
fi
exit "${LS_TEST_EXIT:-0}"
"""


class StandIn:
    def __init__(self, argv_file, monkeypatch):
        self._argv_file = argv_file
        self._monkeypatch = monkeypatch

    def will_write(self, run_json):
        self._monkeypatch.setenv("LS_TEST_RUN_JSON", json.dumps(run_json))

    def argv(self):
        return self._argv_file.read_text(encoding="utf-8").splitlines()


@pytest.fixture
def stand_in(tmp_path, monkeypatch):
    """Point the backend at a stand-in script and at directories of its own."""
    log_dir = tmp_path / "log"
    monkeypatch.setattr(backend, "LOG_BASE", str(log_dir))
    monkeypatch.setattr(backend, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(backend, "STATE_DIR", str(tmp_path / "state"))

    fake_backend = tmp_path / "backend" / "linux_setup_backend.py"
    fake_backend.parent.mkdir(parents=True)
    fake_backend.write_text("", encoding="utf-8")
    script = tmp_path / "scripts" / "provision-security.sh"
    script.parent.mkdir(parents=True)
    script.write_text(STAND_IN, encoding="utf-8")
    script.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))

    argv_file = tmp_path / "argv.txt"
    monkeypatch.setenv("LS_TEST_ARGV_FILE", str(argv_file))
    monkeypatch.setenv("LS_TEST_LOG_DIR", str(log_dir))
    monkeypatch.setenv("LS_TEST_RUN_JSON_NAME", RUN_JSON_NAME)
    monkeypatch.delenv("LS_TEST_RUN_JSON", raising=False)
    monkeypatch.delenv("LS_TEST_EXIT", raising=False)
    monkeypatch.delenv("SUDO_USER", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    return StandIn(argv_file, monkeypatch)


# --- where the report is expected -------------------------------------------

def test_report_path_without_sudo_is_in_the_callers_home(tmp_path, monkeypatch):
    monkeypatch.delenv("SUDO_USER", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path))
    assert backend._report_path() == str(tmp_path / "linux-setup-report" / "latest.md")


def test_report_path_under_sudo_for_a_known_user(monkeypatch):
    me = pwd.getpwuid(os.getuid())
    monkeypatch.setenv("SUDO_USER", me.pw_name)
    monkeypatch.setenv("HOME", "/root")
    assert backend._report_path() == os.path.join(
        me.pw_dir, "linux-setup-report", "latest.md")


def test_report_path_under_sudo_for_an_unknown_user(monkeypatch):
    monkeypatch.setenv("SUDO_USER", "no-such-user-linux-setup-test")
    monkeypatch.setenv("HOME", "/root")
    assert backend._report_path() == "/root/linux-setup-report/latest.md"


# --- which arguments reach the script ---------------------------------------

def test_fix_arguments(stand_in):
    backend.run_provision("fix", profile="lynis.KRNL-5830")
    # The fix id is no profile: passed as --profile too, the script stops
    # at its profile check before it reaches the fix handler.
    assert stand_in.argv() == ["fix", "--fix", "lynis.KRNL-5830"]


def test_audit_arguments_carry_the_profile(stand_in):
    backend.run_provision("audit", profile="server")
    assert stand_in.argv() == ["audit", "--profile", "server"]


def test_harden_arguments_carry_the_profile(stand_in):
    backend.run_provision("harden", profile="minimal")
    assert stand_in.argv() == ["harden", "--profile", "minimal"]


# --- what the caller learns about a fix -------------------------------------

# The script exits 0 in all four cases; only its run JSON tells them apart.
FIX_OUTCOMES = [
    pytest.param(
        {"mode": "fix", "fix_applied": "true", "fix_note": "UFW enabled"},
        True, None,
        id="applied",
    ),
    pytest.param(
        {"mode": "fix", "fix_applied": "false", "fix_error": "sshd validation failed"},
        False, "sshd validation failed",
        id="handler-reports-failure",
    ),
    pytest.param(
        {"mode": "fix", "fix_error": "unknown target"},
        False, "unknown target",
        id="unknown-fix-id",
    ),
    pytest.param(
        {"mode": "fix"},
        False, "the script did not report the fix as applied",
        id="no-handler-ran",
    ),
]


@pytest.mark.parametrize("run_json, applied, problem", FIX_OUTCOMES)
def test_fix_outcome(stand_in, run_json, applied, problem):
    stand_in.will_write(run_json)
    ok, meta = backend.run_provision("fix", profile="some.fix")
    assert ok is applied
    assert meta["ok"] is applied
    assert meta["fix_applied"] is applied
    assert meta["fix_id"] == "some.fix"
    assert meta.get("fix_error") == problem
    assert meta.get("error") == problem


def test_fix_note_reaches_the_caller(stand_in):
    stand_in.will_write({"mode": "fix", "fix_applied": "true", "fix_note": "UFW enabled"})
    _, meta = backend.run_provision("fix", profile="firewall.disabled")
    assert meta["fix_note"] == "UFW enabled"


def test_stored_state_carries_the_fix_outcome(stand_in):
    stand_in.will_write({"mode": "fix", "fix_error": "unknown target"})
    backend.run_provision("fix", profile="no.such.fix")
    state = backend.get_latest()["state"]
    assert state["ok"] is False
    assert state["fix_applied"] is False
    assert state["fix_error"] == "unknown target"


def test_fix_fails_when_the_script_fails(stand_in, monkeypatch):
    # A non-zero exit wins over a run JSON that claims success: that file
    # may be an earlier run's.
    stand_in.will_write({"mode": "fix", "fix_applied": "true"})
    monkeypatch.setenv("LS_TEST_EXIT", "3")
    ok, meta = backend.run_provision("fix", profile="some.fix")
    assert ok is False
    assert meta["returncode"] == 3
    assert meta["fix_applied"] is False
    assert meta["fix_error"] == "provision-security.sh failed (rc=3)"


def test_audit_outcome_needs_no_fix_result(stand_in):
    stand_in.will_write({"mode": "audit", "findings": []})
    ok, meta = backend.run_provision("audit", profile="desktop")
    assert ok is True
    assert meta["findings"] == []
