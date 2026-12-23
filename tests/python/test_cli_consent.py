"""Tests for issue #86 phase C: CLI plan subcommand + consent prompt.

Interactive terminals get a preview + confirmation before harden/fix;
--yes proceeds without prompting. Without a terminal on standard input
(a pipe, cron, a systemd unit) and without --yes, harden and fix apply
nothing and end with exit code 2. A preview that failed ends harden and
plan with exit code 1, nothing asked and nothing applied.
"""

import json
import sys

import pytest

from backend import linux_setup_cli as cli

PLAN = {
    "mode": "plan",
    "profile": "desktop",
    "actions": [{"type": "package", "target": "falco", "action": "install"}],
}
META = {"ok": True, "mode": "harden", "profile": "desktop", "returncode": 0,
        "findings": [], "artifacts": {}}

# What run_plan (backend/linux_setup_backend.py) returns when the preview
# fails: the script is missing, it exits non-zero (stderr is the tail of its
# output, the last line from its die), it runs past the 120 second timeout,
# or it leaves no JSON. The texts are those of the script, of
# subprocess.TimeoutExpired and of json.JSONDecodeError.
PREVIEW_ERRORS = [
    pytest.param({"error": "provision-security.sh not found", "actions": []},
                 id="script-missing"),
    pytest.param({"error": "plan failed (rc=1)",
                  "stderr": "[2026-12-23 09:00:00] Profile: desktop (falco=true aide=true outgoing=allow)\n"
                            "\x1b[1;31m!! LS_APT_LISTS_MAX_AGE must be a number of seconds, not: soon\x1b[0m\n",
                  "actions": []},
                 id="script-failed"),
    pytest.param({"error": "Command '['bash', '/usr/local/lib/linux-setup/scripts/provision-security.sh', "
                           "'plan', '--profile', 'desktop']' timed out after 120 seconds",
                  "actions": []},
                 id="timed-out"),
    pytest.param({"error": "Expecting value: line 1 column 1 (char 0)", "actions": []},
                 id="no-json"),
]

# harden and fix without --yes, and what each hands to run_provision.
APPLY_COMMANDS = [
    pytest.param(["harden"], ("harden", "desktop"), id="harden"),
    pytest.param(["fix", "firewall.disabled"], ("fix", "firewall.disabled"), id="fix"),
]


class Run:
    """What one CLI run did: exit code, output and the stand-ins' calls."""

    def __init__(self):
        self.code = None
        self.plans = []        # profile of each run_plan call
        self.provisions = []   # (mode, profile) of each run_provision call
        self.prompts = []      # text of each input call
        self.out = ""
        self.err = ""


def _cli(monkeypatch, capsys, argv, stdin_tty, answer="y", plan=PLAN):
    """Run cli.main() with argv; stand-ins for run_plan, run_provision,
    sys.stdin and input record what the CLI asked for."""
    run = Run()
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)

    def fake_plan(profile="desktop"):
        run.plans.append(profile)
        return plan

    def fake_provision(mode, profile="", quick=False):
        run.provisions.append((mode, profile))
        return True, META

    class FakeStdin:
        def isatty(self):
            return stdin_tty

    def fake_input(prompt=""):
        run.prompts.append(prompt)
        return answer

    monkeypatch.setattr(cli, "run_plan", fake_plan)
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


@pytest.mark.parametrize("argv, applied", APPLY_COMMANDS)
def test_no_terminal_without_yes(monkeypatch, capsys, argv, applied):
    """Standard input is no terminal (a pipe, cron, a unit) and no --yes:
    nobody can agree, so nothing is computed or applied."""
    run = _cli(monkeypatch, capsys, argv, stdin_tty=False)
    assert run.prompts == []
    assert run.plans == []
    assert run.code == 2
    assert run.provisions == []
    assert run.out == ""
    lines = run.err.splitlines()
    assert len(lines) == 1
    assert lines[0].startswith(f"linux-setup {applied[0]}: ")
    assert "terminal" in lines[0]
    assert "--yes" in lines[0]


@pytest.mark.parametrize("argv, applied", APPLY_COMMANDS)
def test_yes_applies_without_a_terminal(monkeypatch, capsys, argv, applied):
    run = _cli(monkeypatch, capsys, argv + ["--yes"], stdin_tty=False)
    assert run.code == 0
    assert run.provisions == [applied]
    assert run.prompts == []
    assert run.plans == []
    assert run.err == ""


@pytest.mark.parametrize("plan", PREVIEW_ERRORS)
def test_harden_on_a_terminal_with_a_failed_preview(monkeypatch, capsys, plan):
    run = _cli(monkeypatch, capsys, ["harden"], stdin_tty=True, answer="y", plan=plan)
    assert run.plans == ["desktop"]
    assert run.prompts == []
    assert run.provisions == []
    assert run.code == 1
    assert plan["error"] not in run.out
    assert plan["error"] in run.err


@pytest.mark.parametrize("plan", PREVIEW_ERRORS)
def test_plan_text_with_a_failed_preview(monkeypatch, capsys, plan):
    run = _cli(monkeypatch, capsys, ["plan"], stdin_tty=False, plan=plan)
    assert run.provisions == []
    assert run.code == 1
    assert run.out == ""
    assert plan["error"] in run.err


@pytest.mark.parametrize("plan", PREVIEW_ERRORS)
def test_plan_json_with_a_failed_preview(monkeypatch, capsys, plan):
    run = _cli(monkeypatch, capsys, ["plan", "--json"], stdin_tty=False, plan=plan)
    assert run.provisions == []
    assert json.loads(run.out) == plan
    assert run.err == ""
    assert run.code == 1


def test_fix_interactive_cancel_does_not_apply(monkeypatch):
    code, calls = _run(monkeypatch, ["fix", "firewall.disabled"], stdin_tty=True, answer="n")
    assert code == 0
    assert calls == []


def test_fix_interactive_confirm_applies(monkeypatch):
    code, calls = _run(monkeypatch, ["fix", "firewall.disabled"], stdin_tty=True, answer="y")
    assert code == 0
    assert calls == [("fix", "firewall.disabled")]


def test_post_run_output_includes_outcome_report(monkeypatch, capsys):
    code, _ = _run(monkeypatch, ["harden", "--yes"])
    out = capsys.readouterr().out
    assert code == 0
    assert "Status: ok" in out
