"""Tests for issue #128: shell-like output view, Details, fixable set.

Applies to ALL checks (audit, process, AIDE, compliance, harden).
"""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))
sys.path.insert(0, str(REPO_ROOT))

import linux_setup_backend as backend  # noqa: E402
from gui import findings_logic  # noqa: E402


def test_is_fixable_only_known_fix_ids():
    for fid in ("ssh.password_auth_enabled", "firewall.disabled", "lynis.KRNL-5830"):
        assert findings_logic.is_fixable(fid)
    for fid in ("proc.tmp_exec", "proc.deleted_exec", "sysctl.kernel.dmesg_restrict",
                "ssh.permitrootlogin", "aide.changes_detected", "openscap.rule_x",
                "apparmor.disabled", "updates.APT::Periodic::Unattended-Upgrade"):
        assert not findings_logic.is_fixable(fid)


def test_format_finding_details_includes_all_fields():
    f = {"id": "proc.tmp_exec", "title": "Executable in world-writable directory",
         "severity": "high", "status": "unfixed", "source": "processes",
         "pid": "666", "comm": "evil", "exe": "/tmp/evil", "detail": "fixture"}
    text = findings_logic.format_finding_details(f)
    for needle in ("proc.tmp_exec", "high", "processes", "666", "evil", "/tmp/evil", "fixture"):
        assert needle in text


def test_process_check_response_includes_output(monkeypatch):
    def fake_run(cmd, **kwargs):
        class P:
            returncode = 0
            stdout = "== linux-setup process verification ==\nChecked 3 processes\n"
            stderr = ""

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    result = backend.run_process_check()
    assert "Checked 3 processes" in result.get("output", "")


def test_report_script_response_includes_output(monkeypatch):
    def fake_run(cmd, **kwargs):
        out = cmd[cmd.index("--json-out") + 1]
        Path(out).write_text('{"source":"aide","findings":[]}')

        class P:
            returncode = 0
            stdout = "AIDE check output line\n"
            stderr = ""

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    result = backend.run_aide_check()
    assert "AIDE check output line" in result.get("output", "")


def test_run_provision_meta_includes_output(monkeypatch, tmp_path):
    monkeypatch.setattr(backend, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(backend, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(backend, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setattr(backend, "_report_path", lambda: str(tmp_path / "latest.md"))
    fake_script = tmp_path / "scripts" / "provision-security.sh"
    fake_script.parent.mkdir(parents=True, exist_ok=True)
    fake_script.write_text("#!/bin/sh\necho hello-from-script\nexit 0\n")
    fake_script.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "linux_setup_backend.py"))
    ok, meta = backend.run_provision("audit")
    assert "hello-from-script" in meta.get("output", "")


def test_gui_has_output_log_and_new_buttons():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "QPlainTextEdit" in src
    assert "def append_output" in src
    assert "Apply All Fixes" in src
    assert "Show All Details" in src
    assert "Details" in src
    assert "is_fixable" in src, "Apply Fix must be gated on the fixable set"
    assert "_apply_all_fixes" in src
    assert "_show_all_details" in src


def test_gui_handlers_append_output():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    for handler in ("run_audit", "run_process_check", "run_aide_check", "run_compliance_scan"):
        idx = src.index(f"async def {handler}")
        end = src.find("\n    async def ", idx + 1)
        body = src[idx:end if end != -1 else len(src)]
        assert "append_output" in body, f"{handler} must stream output to the log"
