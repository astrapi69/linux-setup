"""Pin: what the GUI says today that is not true (fix round 2026-12-23).

Every assertion marked PIN pins the defect and is turned by the fix commit.
"""

import ast
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))
sys.path.insert(0, str(REPO_ROOT))

from gui import consent, findings_logic  # noqa: E402

MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")


def _method_source(name):
    tree = ast.parse(MAIN_WINDOW)
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return ast.get_source_segment(MAIN_WINDOW, node)
    raise AssertionError(f"{name} not found")


def test_format_applied_of_unapplied_fix_prints_return_code():
    meta = {"mode": "fix", "ok": False, "returncode": 0, "fix_applied": False,
            "fix_error": "sshd validation failed", "error": "sshd validation failed"}
    text = consent.format_applied(meta)
    assert "rc=0" in text  # PIN: misleading return code of a script that exited 0


def test_firewall_consent_promises_a_backup_the_handler_does_not_make():
    text = consent.format_fix_plan("firewall.disabled")
    assert "backup" in text.lower()  # PIN: scripts/provision-security.sh makes none


def test_finding_details_omit_the_solution():
    finding = {"id": "x", "title": "t", "solution": "Run the thing."}
    assert "Run the thing." not in findings_logic.format_finding_details(finding)  # PIN


def test_apply_fix_reports_applied_without_looking_at_the_result():
    body = _method_source("_apply_fix")
    assert "Applied fix" in body  # PIN
    assert "fix_applied" not in body  # PIN


def test_dashboard_says_looks_good_for_every_empty_findings_list():
    body = _method_source("display_findings")
    assert "System looks good" in body  # PIN: unconditional, no run state consulted


def test_harden_plan_is_only_in_the_detailed_text():
    body = _method_source("_confirm_harden")
    assert "setDetailedText(consent.format_plan(plan))" in body  # PIN
