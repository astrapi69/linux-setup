"""The SSH password fix and the consent to apply it without key login.

ssh.password_auth_enabled sets PasswordAuthentication no. On a machine
reached over SSH only with a password that ends the access. The fix
handler of provision-security.sh decides it (tests/bats/ssh_fix_key_login.bats);
these tests cover what the backend and the CLI make of its result.
"""

import json
import sys

from backend import linux_setup_cli as cli
from backend import services as backend

FIX = "ssh.password_auth_enabled"
CONSENT = ("Key login over SSH as alice is not confirmed (no: alice has no usable "
           "public key in /home/alice/.ssh/authorized_keys).")
LEFT_OUT = {"ok": False, "mode": "fix", "profile": FIX, "fix_id": FIX, "returncode": 0,
            "fix_applied": False, "fix_error": "Left out: " + CONSENT,
            "error": "Left out: " + CONSENT, "fix_consent": CONSENT,
            "findings": [], "artifacts": {}}
APPLIED = {"ok": True, "mode": "fix", "profile": FIX, "fix_id": FIX, "returncode": 0,
           "fix_applied": True, "fix_note": "SSH password auth disabled",
           "findings": [], "artifacts": {}}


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


def test_pin_the_cli_runs_the_fix_once_and_asks_nothing_more(monkeypatch, capsys):
    """Today: the CLI runs the fix once after its consent; a result that
    asks for consent is reported as not applied."""
    run = _cli(monkeypatch, capsys, ["fix", FIX], stdin_tty=True, answers=["y"],
               results=[LEFT_OUT])
    assert [p[:2] for p in run.provisions] == [("fix", FIX)]
    assert len(run.prompts) == 1
    assert run.code == 1


def test_pin_run_provision_does_not_pass_on_fix_consent(monkeypatch, tmp_path):
    """Today: the backend's result of a fix has no fix_consent."""
    _stand_in_script(monkeypatch, tmp_path, {"mode": "fix", "fix_applied": "false",
                                              "fix_error": "Left out: " + CONSENT,
                                              "fix_consent": CONSENT})
    ok, meta = backend.run_provision("fix", profile=FIX)
    assert ok is False
    assert meta["fix_error"] == "Left out: " + CONSENT
    assert "fix_consent" not in meta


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
