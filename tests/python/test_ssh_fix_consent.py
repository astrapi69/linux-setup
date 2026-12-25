"""The SSH password fix and the consent to apply it without key login.

ssh.password_auth_enabled sets PasswordAuthentication no. On a machine
reached over SSH only with a password that ends the access. The fix
handler of provision-security.sh asks scripts/check-ssh-key-login.sh first
and, without a yes, leaves the fix out unless LS_SSH_FIX_CONSENT holds the
consent text of its answer of now (tests/bats/ssh_fix_key_login.bats). These
tests cover what the backend and the CLI make of its result: the backend
passes the text on as fix_consent, and the CLI asks on a terminal and runs
the fix once more with the text that was agreed to.
"""

import json
import re
import sys

import pytest

from backend import linux_setup_cli as cli
from backend import services as backend
from gui import consent
from script_producers import script_text

FIX = "ssh.password_auth_enabled"
CONSENT = ("Key login over SSH as alice is not confirmed (no: alice has no usable "
           "public key in /home/alice/.ssh/authorized_keys). This fix switches "
           "password login over SSH off although no working key login was found: "
           "a machine reached only over SSH can then no longer be entered.")
DELIBERATELY = ("To apply it all the same, run sudo linux-setup fix "
                "ssh.password_auth_enabled on a terminal and agree to this text there.")
LEFT_OUT = {"ok": False, "mode": "fix", "profile": FIX, "fix_id": FIX, "returncode": 0,
            "fix_applied": False, "fix_error": f"Left out: {CONSENT} {DELIBERATELY}",
            "error": f"Left out: {CONSENT} {DELIBERATELY}", "fix_consent": CONSENT,
            "findings": [], "artifacts": {}}
APPLIED = {"ok": True, "mode": "fix", "profile": FIX, "fix_id": FIX, "returncode": 0,
           "fix_applied": True, "fix_note": "SSH password auth disabled",
           "findings": [], "artifacts": {}}
NOT_VALID = {"ok": False, "mode": "fix", "profile": FIX, "fix_id": FIX, "returncode": 0,
             "fix_applied": False, "fix_error": "sshd validation failed",
             "error": "sshd validation failed", "findings": [], "artifacts": {}}
OTHER_ANSWER = dict(LEFT_OUT, fix_consent=CONSENT.replace("no: alice has no usable public "
                                                          "key in /home/alice/.ssh/authorized_keys",
                                                          "cannot tell: a file system that may be gone"))


class Run:
    """What one CLI run did: exit code, output and the stand-ins' calls."""

    def __init__(self):
        self.code = None
        self.provisions = []   # (mode, profile, extra_env) of each run_provision call
        self.prompts = []
        self.out = ""
        self.err = ""


def _cli(monkeypatch, capsys, argv, stdin_tty, answers, results):
    run = Run()
    results = list(results)
    answers = list(answers)
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)

    def fake_provision(mode, profile="", quick=False, extra_env=None):
        run.provisions.append((mode, profile, extra_env))
        meta = results.pop(0)
        return meta["ok"], meta

    class FakeStdin:
        def isatty(self):
            return stdin_tty

    def fake_input(prompt=""):
        run.prompts.append(prompt)
        return answers.pop(0)

    monkeypatch.setattr(cli, "run_provision", fake_provision)
    monkeypatch.setattr(sys, "stdin", FakeStdin())
    monkeypatch.setattr("builtins.input", fake_input)
    try:
        cli.main()
        run.code = 0
    except SystemExit as exc:
        run.code = exc.code or 0
    captured = capsys.readouterr()
    run.out, run.err = captured.out, captured.err
    return run


# --- the CLI -------------------------------------------------------------------

def test_on_a_terminal_the_cli_shows_the_consent_text_and_runs_the_fix_with_it(monkeypatch, capsys):
    run = _cli(monkeypatch, capsys, ["fix", FIX], stdin_tty=True, answers=["y", "y"],
               results=[LEFT_OUT, APPLIED])
    assert run.provisions == [("fix", FIX, None), ("fix", FIX, {"LS_SSH_FIX_CONSENT": CONSENT})]
    assert len(run.prompts) == 2
    assert run.prompts[1] == "Apply this fix all the same? [y/N] "
    # The text stands before the question, whole.
    assert CONSENT in run.out.split("Status:")[0]
    assert "Status: ok" in run.out
    assert run.code == 0


def test_a_no_to_the_consent_text_leaves_the_fix_out(monkeypatch, capsys):
    run = _cli(monkeypatch, capsys, ["fix", FIX], stdin_tty=True, answers=["y", "n"],
               results=[LEFT_OUT])
    assert run.provisions == [("fix", FIX, None)]
    assert "Cancelled: the fix stays left out, nothing was changed." in run.out
    assert run.code == 1


def test_yes_without_a_terminal_does_not_agree_and_says_how_to_apply_it(monkeypatch, capsys):
    run = _cli(monkeypatch, capsys, ["fix", FIX, "--yes"], stdin_tty=False, answers=[],
               results=[LEFT_OUT])
    assert run.provisions == [("fix", FIX, None)]
    assert run.prompts == []
    assert f"Error: Left out: {CONSENT} {DELIBERATELY}" in run.out
    assert run.code == 1


def test_yes_on_a_terminal_still_asks_for_the_consent_text(monkeypatch, capsys):
    """--yes skips the question before the fix; it does not stand for the
    consent to a text it has not seen."""
    run = _cli(monkeypatch, capsys, ["fix", FIX, "--yes"], stdin_tty=True, answers=["y"],
               results=[LEFT_OUT, APPLIED])
    assert run.prompts == ["Apply this fix all the same? [y/N] "]
    assert run.provisions[1] == ("fix", FIX, {"LS_SSH_FIX_CONSENT": CONSENT})
    assert run.code == 0


def test_an_answer_that_changed_before_the_second_run_is_not_asked_again(monkeypatch, capsys):
    run = _cli(monkeypatch, capsys, ["fix", FIX], stdin_tty=True, answers=["y", "y"],
               results=[LEFT_OUT, OTHER_ANSWER])
    # The second run gave another text: it is reported, not asked about.
    assert len(run.provisions) == 2
    assert len(run.prompts) == 2
    assert "Status: failed" in run.out
    assert run.code == 1


@pytest.mark.parametrize("result", [APPLIED, NOT_VALID], ids=["applied", "not-valid"])
def test_a_result_without_a_consent_text_is_not_asked_about(monkeypatch, capsys, result):
    run = _cli(monkeypatch, capsys, ["fix", FIX], stdin_tty=True, answers=["y"],
               results=[result])
    assert [p[2] for p in run.provisions] == [None]
    assert len(run.prompts) == 1


def test_the_cli_hands_the_text_in_the_variable_the_fix_handler_reads():
    script = script_text("provision-security.sh")
    assert cli.FIX_CONSENT_ENV == "LS_SSH_FIX_CONSENT"
    assert re.search(r'"\$\{LS_SSH_FIX_CONSENT:-\}" == "\$SSH_FIX_CONSENT"', script)
    assert 'json_add "fix_consent" "$SSH_FIX_CONSENT"' in script


# --- the backend ---------------------------------------------------------------

def test_run_provision_passes_the_consent_text_of_a_fix_left_out_on(monkeypatch, tmp_path):
    _stand_in_script(monkeypatch, tmp_path, {"mode": "fix", "fix_applied": "false",
                                              "fix_error": f"Left out: {CONSENT} {DELIBERATELY}",
                                              "fix_consent": CONSENT})
    ok, meta = backend.run_provision("fix", profile=FIX)
    assert ok is False
    assert meta["fix_error"] == f"Left out: {CONSENT} {DELIBERATELY}"
    assert meta["fix_consent"] == CONSENT


def test_an_applied_fix_has_no_consent_text(monkeypatch, tmp_path):
    _stand_in_script(monkeypatch, tmp_path, {"mode": "fix", "fix_applied": "true",
                                              "fix_note": "SSH password auth disabled",
                                              "fix_consent": CONSENT})
    ok, meta = backend.run_provision("fix", profile=FIX)
    assert ok is True
    assert "fix_consent" not in meta


# --- the GUI -------------------------------------------------------------------

def test_apply_all_fixes_says_that_it_never_agrees_for_you():
    text = consent.format_apply_all_plan([{"id": FIX, "title": "SSH password login"}])
    assert consent.APPLY_ALL_SSH_FIX_NOTE in text
    other = consent.format_apply_all_plan([{"id": "firewall.disabled", "title": "Firewall"}])
    assert consent.APPLY_ALL_SSH_FIX_NOTE not in other


def _stand_in_script(monkeypatch, tmp_path, run_json):
    """A provision-security.sh that writes run_json as its run's JSON."""
    from backend.storage import reports as report_store, runs as run_files, state as state_store

    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    fake_backend = tmp_path / "backend" / "services.py"
    fake_backend.parent.mkdir(parents=True, exist_ok=True)
    fake_backend.write_text("", encoding="utf-8")
    script = tmp_path / "scripts" / "provision-security.sh"
    script.parent.mkdir(parents=True, exist_ok=True)
    (tmp_path / "run.json").write_text(json.dumps(run_json), encoding="utf-8")
    monkeypatch.setenv("LS_TEST_LOG_DIR", str(tmp_path / "log"))
    monkeypatch.setenv("LS_TEST_RUN_JSON", str(tmp_path / "run.json"))
    script.write_text(
        "#!/usr/bin/env bash\n"
        'cp "$LS_TEST_RUN_JSON" "$LS_TEST_LOG_DIR/provision-security_$LS_RUN_STAMP.json"\n'
        "exit 0\n",
        encoding="utf-8",
    )
    script.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))
