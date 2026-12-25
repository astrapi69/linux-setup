"""Smoke tests for backend/services.py.

They pin today's behavior with isolated temporary directories; no real
provisioning runs here. Defect-specific tests live with their fix PRs.
"""

import json

from backend import services as backend
from backend.storage import reports as report_store, runs as run_files, state as state_store


def _isolate_dirs(tmp_path, monkeypatch):
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))


def test_get_latest_without_runs(tmp_path, monkeypatch):
    _isolate_dirs(tmp_path, monkeypatch)
    result = backend.get_latest()
    assert result["state"] is None
    assert result["info"] == "No runs yet."


def test_get_latest_reads_state(tmp_path, monkeypatch):
    _isolate_dirs(tmp_path, monkeypatch)
    state_dir = tmp_path / "state"
    state_dir.mkdir(parents=True)
    (state_dir / "latest.json").write_text(
        json.dumps({"ok": True, "mode": "audit"}), encoding="utf-8"
    )
    result = backend.get_latest()
    assert result["state"]["ok"] is True
    assert result["state"]["mode"] == "audit"


def test_run_provision_reports_missing_script(tmp_path, monkeypatch):
    _isolate_dirs(tmp_path, monkeypatch)
    # Point __file__ into an empty tree so the script lookup fails.
    fake_backend = tmp_path / "backend" / "services.py"
    fake_backend.parent.mkdir(parents=True)
    fake_backend.write_text("", encoding="utf-8")
    monkeypatch.setattr(backend, "__file__", str(fake_backend))
    ok, meta = backend.run_provision("audit")
    assert ok is False
    assert "not found" in meta["error"]