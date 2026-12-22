"""Tests for issue #120: diagnosable backend errors + central GUI feedback."""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_backend as backend  # noqa: E402


def test_report_script_error_includes_returncode_and_stderr(monkeypatch):
    def fake_run(cmd, **kwargs):
        class P:
            returncode = 3
            stderr = "aide not found; install it with scripts/install-aide.sh"
            stdout = ""

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    result = backend.run_aide_check()
    assert result["findings"] == []
    assert result.get("returncode") == 3
    assert "aide not found" in result.get("stderr", "")


def test_process_check_error_includes_returncode_and_stderr(monkeypatch):
    def fake_run(cmd, **kwargs):
        class P:
            returncode = 2
            stderr = "proc root not found"
            stdout = ""

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    result = backend.run_process_check()
    assert result.get("returncode") == 2
    assert "proc root" in result.get("stderr", "")


def test_gui_has_central_progress_and_error_display():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "def display_error" in src
    assert "def _begin_action" in src
    # error cards render plain text (no &#x27; escaping artifacts)
    assert "TextFormat.PlainText" in src
    # every action handler must surface errors centrally
    for handler in ("run_audit", "run_process_check", "run_aide_check",
                    "run_compliance_scan", "open_backups", "apply_all_safe",
                    "_apply_fix", "_restore_backup", "load_latest"):
        idx = src.index(f"async def {handler}(") if f"async def {handler}(" in src else src.index(f"def {handler}(")
        end = src.find("\n    async def ", idx + 1)
        end = end if end != -1 else src.find("\n    def ", idx + 1)
        body = src[idx:end if end != -1 else len(src)]
        assert "display_error" in body, f"{handler} must show errors centrally"


def test_gui_audit_displays_returned_findings():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    idx = src.index("async def run_audit")
    body = src[idx:src.find("\n    async def ", idx + 1)]
    assert "display_findings" in body
    assert 'meta.get("findings"' in body or "meta.get('findings'" in body


def test_gui_surfaces_report_errors_instead_of_zero_findings():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    for handler in ("run_process_check", "run_aide_check", "run_compliance_scan"):
        idx = src.index(f"async def {handler}")
        body = src[idx:src.find("\n    async def ", idx + 1)]
        assert 'report.get("error")' in body, f"{handler} must check report errors"


def test_gui_apply_all_safe_handles_preview_errors():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    idx = src.index("async def apply_all_safe")
    body = src[idx:src.find("\n    async def ", idx + 1)]
    assert 'plan.get("error")' in body
