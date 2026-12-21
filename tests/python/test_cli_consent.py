"""Tests for issue #86 phase C: CLI plan subcommand + consent prompt.

Interactive terminals get a preview + confirmation before harden/fix;
non-interactive runs (pipes, CI) and --yes proceed without prompting.
"""

import json
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_cli as cli  # noqa: E402

PLAN = {
    "mode": "plan",
    "profile": "desktop",
    "actions": [{"type": "package", "target": "falco", "action": "install"}],
}
META = {"ok": True, "mode": "harden", "profile": "desktop", "returncode": 0,
        "findings": [], "artifacts": {}}


def _run(monkeypatch, argv, stdin_tty=False, answer=None):
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)
    monkeypatch.setattr(cli, "run_plan", lambda profile="desktop": PLAN)
    calls = []

    def fake_provision(mode, profile="", quick=False):
        calls.append((mode, profile))
        return True, META

    monkeypatch.setattr(cli, "run_provision", fake_provision)

    class FakeStdin:
        def isatty(self):
            return stdin_tty

    monkeypatch.setattr(sys, "stdin", FakeStdin())
    if answer is not None:
        monkeypatch.setattr("builtins.input", lambda *a: answer)
    else:
        def no_input(*a):
            raise AssertionError("must not prompt")
        monkeypatch.setattr("builtins.input", no_input)

    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code, calls


def test_plan_prints_formatted_preview(monkeypatch, capsys):
    code, calls = _run(monkeypatch, ["plan"])
    out = capsys.readouterr().out
    assert code == 0
    assert calls == []
    assert "Nothing has been changed yet" in out
    assert "falco" in out


def test_plan_json_flag_prints_raw_json(monkeypatch, capsys):
    code, _ = _run(monkeypatch, ["plan", "--json"])
    out = capsys.readouterr().out
    assert code == 0
    assert json.loads(out) == PLAN


def test_harden_interactive_cancel_does_not_apply(monkeypatch, capsys):
    code, calls = _run(monkeypatch, ["harden"], stdin_tty=True, answer="n")
    out = capsys.readouterr().out
    assert code == 0
    assert calls == []
    assert "Cancelled" in out


def test_harden_interactive_confirm_applies(monkeypatch, capsys):
    code, calls = _run(monkeypatch, ["harden"], stdin_tty=True, answer="y")
    assert code == 0
    assert calls == [("harden", "desktop")]


def test_harden_yes_skips_prompt(monkeypatch):
    code, calls = _run(monkeypatch, ["harden", "--yes"], stdin_tty=True)
    assert code == 0
    assert calls == [("harden", "desktop")]


def test_harden_non_tty_proceeds_without_prompt(monkeypatch):
    code, calls = _run(monkeypatch, ["harden"], stdin_tty=False)
    assert code == 0
    assert calls == [("harden", "desktop")]


def test_fix_interactive_cancel_does_not_apply(monkeypatch):
    code, calls = _run(monkeypatch, ["fix", "firewall.disabled"], stdin_tty=True, answer="n")
    assert code == 0
    assert calls == []


def test_post_run_output_includes_outcome_report(monkeypatch, capsys):
    code, _ = _run(monkeypatch, ["harden", "--yes"])
    out = capsys.readouterr().out
    assert code == 0
    assert "Status: ok" in out
