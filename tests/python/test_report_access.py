"""Tests for issue #130: report ownership and caller-home reports."""

from pathlib import Path

from backend import services as backend
from backend import linux_setupd
from backend.storage import reports as report_store, runs as run_files, state as state_store

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_run_provision_passes_extra_env(monkeypatch, tmp_path):
    captured = {}

    def fake_run(cmd, **kwargs):
        captured["env"] = kwargs.get("env", {})

        class P:
            returncode = 0

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setattr(backend, "_report_path", lambda: str(tmp_path / "latest.md"))
    fake_script = tmp_path / "scripts" / "provision-security.sh"
    fake_script.parent.mkdir(parents=True, exist_ok=True)
    fake_script.write_text("#!/bin/sh\nexit 0\n")
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "services.py"))
    backend.run_provision("audit", extra_env={"SUDO_USER": "alice", "HOME": "/root"})
    assert captured["env"]["SUDO_USER"] == "alice"


def test_daemon_resolves_caller_uid_for_report_home():
    src = (REPO_ROOT / "backend" / "linux_setupd.py").read_text(encoding="utf-8")
    assert "GetConnectionUnixUserID" in src
    assert "extra_env" in src
    assert "_caller_env" in src


def test_provision_writes_the_report_copy_as_the_invoking_user():
    # The copy in the invoking user's home is that user's own file: a
    # process with the user's ids writes it, root hands nothing over.
    src = (REPO_ROOT / "scripts" / "provision-security.sh").read_text(encoding="utf-8")
    assert 'setpriv --reuid="$REPORT_UID" --regid="$REPORT_GID" --init-groups' in src
    assert 'chown "${SUDO_USER:-root}"' not in src


def test_gui_open_report_falls_back_to_backend_report():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    idx = src.index("def open_report")
    body = src[idx:]
    assert "/var/lib/linux-setup/reports/latest.md" in body
