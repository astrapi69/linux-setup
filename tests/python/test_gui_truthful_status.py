"""The GUI must report the real state and outcome (fix round 2026-12-23).

Every decision about what to tell the user lives in the Qt-free modules
gui/findings_logic.py and gui/consent.py and is tested here by running it.
CI has no PySide6, so main_window.py is only checked for its wiring (it
calls the functions and no longer holds the untrue strings).
"""

import ast
import re
from pathlib import Path

import pytest

from backend.core.fixes import FIXES
from gui import consent, findings_logic

REPO_ROOT = Path(__file__).resolve().parents[2]

MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
PROVISION = (REPO_ROOT / "scripts" / "provision-security.sh").read_text(encoding="utf-8")


def _method_source(name):
    tree = ast.parse(MAIN_WINDOW)
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return ast.get_source_segment(MAIN_WINDOW, node)
    raise AssertionError(f"{name} not found")


# --- finding 2: dashboard text for an empty findings list ---------------------

AUDIT_CLEAN = {"mode": "audit", "ok": True, "returncode": 0, "findings": []}


@pytest.mark.parametrize(
    "case, state, must_contain",
    [
        ("no state at all (first start)", None, "No audit"),
        ("empty state", {}, "No audit"),
        ("state is not a dict", "garbage", "No audit"),
        ("last run was a fix that was applied",
         {"mode": "fix", "ok": True, "fix_applied": True, "fix_id": "firewall.disabled",
          "findings": []}, "firewall.disabled"),
        ("last run was a fix that was not applied",
         {"mode": "fix", "ok": False, "returncode": 0, "fix_id": "ssh.password_auth_enabled",
          "fix_applied": False, "fix_error": "sshd validation failed",
          "error": "sshd validation failed", "findings": []}, "sshd validation failed"),
        ("failed audit with a reason",
         {"mode": "audit", "ok": False, "returncode": 1, "error": "boom", "findings": []}, "boom"),
        ("failed audit without a reason",
         {"mode": "audit", "ok": False, "returncode": 3, "findings": []}, "3"),
        ("audit state without a findings key",
         {"mode": "audit", "ok": True, "returncode": 0}, "no findings list"),
        ("audit state whose findings is not a list",
         {"mode": "audit", "ok": True, "returncode": 0, "findings": None}, "no findings list"),
        ("last run of another mode",
         {"mode": "plan", "ok": True, "findings": []}, "plan"),
    ],
)
def test_empty_view_never_says_all_clear_without_a_completed_audit(case, state, must_contain):
    text = findings_logic.empty_view_message(state)
    assert "looks good" not in text.lower(), case
    assert must_contain.lower() in text.lower(), case


def test_fix_run_tells_the_user_to_audit_to_see_the_current_state():
    state = {"mode": "fix", "ok": True, "fix_applied": True, "fix_id": "firewall.disabled",
             "findings": []}
    assert "audit" in findings_logic.empty_view_message(state).lower()


@pytest.mark.parametrize("mode", ["audit", "harden"])
def test_empty_view_says_all_clear_for_a_completed_audit_or_harden(mode):
    state = dict(AUDIT_CLEAN, mode=mode)
    assert "looks good" in findings_logic.empty_view_message(state).lower()


def test_empty_view_all_clear_needs_ok_true():
    state = dict(AUDIT_CLEAN, ok=False)
    assert "looks good" not in findings_logic.empty_view_message(state).lower()
    state = dict(AUDIT_CLEAN)
    del state["ok"]
    assert "looks good" not in findings_logic.empty_view_message(state).lower()


def test_last_run_status_reflects_what_ran():
    text, good = findings_logic.last_run_status(
        {"mode": "audit", "ok": True, "ts": "2026-12-23T10:00:00Z",
         "findings": [{"id": "a"}, {"id": "b"}]})
    assert good and "2 findings" in text and "2026-12-23T10:00:00Z" in text

    text, good = findings_logic.last_run_status(
        {"mode": "fix", "ok": True, "fix_applied": True, "fix_id": "firewall.disabled",
         "ts": "t", "findings": []})
    assert good and "firewall.disabled" in text and "0 findings" not in text

    text, good = findings_logic.last_run_status(
        {"mode": "fix", "ok": False, "fix_applied": False, "fix_id": "x", "ts": "t",
         "fix_error": "unknown target", "findings": []})
    assert not good and "not applied" in text and "unknown target" in text

    text, good = findings_logic.last_run_status(
        {"mode": "audit", "ok": False, "returncode": 2, "ts": "t", "findings": []})
    assert not good and "failed" in text

    text, good = findings_logic.last_run_status(None)
    assert not good and "No run" in text


# --- finding 1: outcome of a fix ----------------------------------------------

def test_fix_outcome_applied_needs_ok_and_fix_applied():
    applied, message = findings_logic.fix_outcome(
        "firewall.disabled", {"ok": True, "fix_applied": True, "fix_note": "UFW enabled"})
    assert applied is True
    assert "firewall.disabled" in message and "UFW enabled" in message


@pytest.mark.parametrize(
    "case, result, reason",
    [
        ("script exited 0 but did not apply the fix",
         {"ok": False, "returncode": 0, "fix_applied": False,
          "fix_error": "sshd validation failed", "error": "sshd validation failed"},
         "sshd validation failed"),
        ("fix_error is preferred over error",
         {"ok": False, "fix_applied": False, "fix_error": "specific", "error": "generic"},
         "specific"),
        ("only error is present",
         {"ok": False, "fix_applied": False, "error": "script failed (rc=1)"},
         "script failed (rc=1)"),
        ("ok true but the fix was not reported as applied",
         {"ok": True}, "not reported"),
        ("fix_applied true but ok false",
         {"ok": False, "fix_applied": True, "error": "state not saved"}, "state not saved"),
        ("fix_applied is the string false",
         {"ok": True, "fix_applied": "false"}, "not reported"),
        ("empty result", {}, "not reported"),
        ("result is not a dict", None, "no result"),
    ],
)
def test_fix_outcome_failed_says_why(case, result, reason):
    applied, message = findings_logic.fix_outcome("ssh.password_auth_enabled", result)
    assert applied is False, case
    assert "ssh.password_auth_enabled" in message, case
    assert reason in message, case
    assert "applied fix" not in message.lower() or "not applied" in message.lower(), case


def test_fix_batch_summary_reports_each_fix():
    outcomes = [
        ("firewall.disabled", True, "Applied fix firewall.disabled: UFW enabled"),
        ("ssh.password_auth_enabled", False,
         "Fix ssh.password_auth_enabled was not applied: sshd validation failed"),
    ]
    text, any_applied = findings_logic.fix_batch_summary(outcomes)
    assert any_applied is True
    assert "1/2" in text
    assert "ssh.password_auth_enabled" in text and "sshd validation failed" in text


def test_fix_batch_summary_all_failed_and_all_applied():
    failed = [("a", False, "Fix a was not applied: r1"), ("b", False, "Fix b was not applied: r2")]
    text, any_applied = findings_logic.fix_batch_summary(failed)
    assert any_applied is False
    assert "0/2" in text and "r1" in text and "r2" in text

    done = [("a", True, "Applied fix a"), ("b", True, "Applied fix b")]
    text, any_applied = findings_logic.fix_batch_summary(done)
    assert any_applied is True
    assert "2/2" in text and "not applied" not in text.lower()


# --- finding 4: format_applied ------------------------------------------------

def test_format_applied_unapplied_fix_has_no_misleading_return_code():
    meta = {"mode": "fix", "profile": "ssh.password_auth_enabled", "ok": False,
            "returncode": 0, "fix_id": "ssh.password_auth_enabled", "fix_applied": False,
            "fix_error": "sshd validation failed", "error": "sshd validation failed",
            "findings": []}
    text = consent.format_applied(meta)
    assert "Status: failed" in text
    assert "rc=" not in text
    assert "sshd validation failed" in text
    assert "Findings:" not in text  # a fix run carries no findings


def test_format_applied_shows_reason_from_fix_error_when_error_is_absent():
    meta = {"mode": "fix", "ok": False, "returncode": 0, "fix_applied": False,
            "fix_error": "unknown target"}
    assert "unknown target" in consent.format_applied(meta)


def test_format_applied_applied_fix():
    meta = {"mode": "fix", "ok": True, "returncode": 0, "fix_id": "firewall.disabled",
            "fix_applied": True, "fix_note": "UFW enabled", "findings": []}
    text = consent.format_applied(meta)
    assert "Status: ok" in text
    assert "firewall.disabled" in text and "UFW enabled" in text


def test_format_applied_keeps_return_code_for_a_script_that_failed():
    meta = {"mode": "harden", "profile": "desktop", "ok": False, "returncode": 2,
            "findings": []}
    text = consent.format_applied(meta)
    assert "Status: failed (rc=2)" in text


def test_format_applied_without_return_code_prints_no_placeholder():
    text = consent.format_applied({"mode": "harden", "ok": False})
    assert "Status: failed" in text
    assert "rc=" not in text


# --- finding 3: consent texts must match the fix handler ----------------------

def _handler_block(fix_id):
    match = re.search(rf"^    {re.escape(fix_id)}\)\n(.*?)^      ;;", PROVISION,
                      re.S | re.M)
    assert match, f"no case {fix_id} in scripts/provision-security.sh"
    return match.group(1)


def test_every_fix_has_a_description_and_a_handler():
    assert set(consent.FIX_DESCRIPTIONS) == set(findings_logic.FIXABLE_IDS)
    for fix_id in consent.FIX_DESCRIPTIONS:
        _handler_block(fix_id)


@pytest.mark.parametrize("fix_id", sorted(consent.FIX_DESCRIPTIONS))
def test_consent_promises_a_backup_only_where_the_handler_makes_one(fix_id):
    desc = consent.format_fix_plan(fix_id).lower()
    promises = "backup" in desc and "no backup" not in desc
    makes = "backup_config" in _handler_block(fix_id)
    assert promises == makes, fix_id


def test_firewall_consent_says_what_it_does():
    text = consent.format_fix_plan("firewall.disabled")
    assert "ufw --force enable" in text
    # The fix backs up the UFW files it changes, as harden does.
    assert "no backup" not in text.lower()
    assert "backup of each UFW file" in text


def test_firewall_fix_backs_up_before_ufw_runs_and_drops_unchanged_backups_after():
    """The UFW files are backed up before ufw writes them, and the backups of
    the files ufw left alone are dropped after its last call."""
    block = _handler_block("firewall.disabled")
    assert block.index("backup_config_ufw_files") < block.index("ufw_allow_ssh")
    assert block.rindex("ufw --force enable") < block.index("backup_drop_unchanged_ufw_files")


def test_firewall_consent_names_the_ssh_rule_the_handler_adds():
    """The handler adds the SSH rule before it enables UFW; the text says so."""
    block = _handler_block("firewall.disabled")
    assert block.index("ufw_allow_ssh") < block.index("ufw --force enable")
    text = consent.format_fix_plan("firewall.disabled")
    assert text.index("SSH") < text.index("ufw --force enable")
    assert "not enabled" in text


def test_default_fix_plan_makes_no_backup_promise_for_an_unknown_fix():
    text = consent.format_fix_plan("some.unknown_fix")
    assert "some.unknown_fix" in text
    assert "backup" not in text.lower()
    assert "not applied" in text.lower() or "changes nothing" in text.lower()


def test_apply_all_plan_lists_fixes_and_promises_no_blanket_backup():
    fixable = [{"id": "firewall.disabled", "title": "Firewall is off"},
               {"id": "ssh.password_auth_enabled", "title": "SSH password auth"}]
    text = consent.format_apply_all_plan(fixable)
    assert "2 fix" in text
    assert "firewall.disabled: Firewall is off" in text
    assert "ssh.password_auth_enabled: SSH password auth" in text
    assert "backups are created before changes" not in text.lower()


@pytest.mark.parametrize("fix_id", sorted(FIXES))
def test_apply_all_plan_says_for_each_fix_what_the_catalog_says_of_its_backup(fix_id):
    # The catalog (backend/core/fixes.py) is bound to the handler by
    # test_core_fixes.py; the text follows the catalog, not a sentence of its own.
    text = consent.format_apply_all_plan([{"id": fix_id, "title": "T"}])
    assert f"- {fix_id}: T (" in text
    if FIXES[fix_id]["backup"]:
        assert "backs up each file it changes first" in text
        assert "no backup" not in text
        assert "/var/backups/linux-setup" in text
    else:
        assert "makes no backup" in text
        assert "backs up" not in text
        assert "/var/backups" not in text


def test_apply_all_plan_does_not_say_the_firewall_fix_makes_no_backup():
    text = consent.format_apply_all_plan([{"id": "firewall.disabled", "title": "x"}])
    assert "no backup" not in text


def test_apply_all_plan_promises_nothing_for_a_fix_without_a_handler():
    text = consent.format_apply_all_plan([{"id": "some.unknown_fix", "title": "x"}])
    assert "- some.unknown_fix: x (no handler is known; changes nothing)" in text
    assert "backs up" not in text and "/var/backups" not in text


# --- finding 5: the plan is visible without an extra click --------------------

PLAN = {
    "profile": "server",
    "actions": [
        {"type": "package", "target": "falco", "action": "install"},
        {"type": "config", "target": "/etc/sysctl.d/99-linux-setup.conf", "action": "create"},
    ],
}


def test_harden_review_body_lists_every_change_and_the_header_hides_nothing():
    header, body = consent.harden_review_texts(PLAN)
    assert "falco" in body and "/etc/sysctl.d/99-linux-setup.conf" in body
    assert "Nothing has been" in header
    assert "details" not in header.lower()
    assert body == consent.format_plan(PLAN)


def test_harden_review_scales_to_a_long_plan():
    plan = {"profile": "server", "actions": [
        {"type": "package", "target": f"pkg{i}", "action": "install"} for i in range(300)]}
    _, body = consent.harden_review_texts(plan)
    assert "pkg0" in body and "pkg299" in body


# --- wiring of main_window.py (Qt code, not importable in CI) -----------------

def test_apply_fix_decides_through_fix_outcome():
    body = _method_source("_apply_fix")
    assert "findings_logic.fix_outcome" in body
    assert "Applied fix" not in body


def test_apply_fixes_loop_decides_through_fix_outcome_and_summary():
    body = _method_source("_apply_fixes_loop")
    assert "findings_logic.fix_outcome" in body
    assert "findings_logic.fix_batch_summary" in body


def test_dashboard_uses_the_state_aware_messages():
    assert "System looks good" not in MAIN_WINDOW
    assert "findings_logic.empty_view_message" in _method_source("load_latest")
    assert "findings_logic.last_run_status" in _method_source("load_latest")


def test_harden_confirmation_shows_the_plan_in_the_visible_text():
    body = _method_source("_confirm_harden")
    assert "setDetailedText" not in body
    assert "consent.harden_review_texts" in body
    assert "QPlainTextEdit" in body


# --- finding 6: solution in the details ---------------------------------------

def test_finding_details_show_detail_and_solution():
    finding = {"id": "x", "title": "t", "detail": "why it matters",
               "solution": "Run the thing."}
    text = findings_logic.format_finding_details(finding)
    assert "Detail: why it matters" in text
    assert "Solution: Run the thing." in text


def test_finding_details_without_solution_have_no_solution_line():
    text = findings_logic.format_finding_details({"id": "x", "title": "t"})
    assert "Solution" not in text
