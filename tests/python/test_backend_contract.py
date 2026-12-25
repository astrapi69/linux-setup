"""Pin tests for the backend report contract (issue #7).

RL-002 commit 1 pins TODAY'S defective behavior (green); the fix commit
flips the assertions. The stub provision script writes a findings JSON
like the real one, so no real provisioning runs here.
"""

import json
import os

from backend import services as backend
from backend.storage import reports as report_store, runs as run_files, state as state_store

FINDINGS_DOC = {
    "findings": [
        {
            "id": "lynis.TEST-1",
            "title": "t",
            "severity": "high",
            "status": "unfixed",
            "source": "lynis",
        }
    ]
}


def _isolate_dirs(tmp_path, monkeypatch):
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))


def _stub_tree(tmp_path, monkeypatch):
    fake_backend = tmp_path / "backend" / "services.py"
    fake_backend.parent.mkdir(parents=True, exist_ok=True)
    fake_backend.write_text("", encoding="utf-8")
    scripts = tmp_path / "scripts"
    scripts.mkdir(parents=True, exist_ok=True)
    stub = scripts / "provision-security.sh"
    stub.write_text(
        "#!/usr/bin/env bash\n"
        'mkdir -p "$LS_TEST_LOG_BASE"\n'
        "cat > \"$LS_TEST_LOG_BASE/provision-security_$LS_RUN_STAMP.json\" <<'JSON'\n"
        + json.dumps(FINDINGS_DOC)
        + "\nJSON\nexit 0\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))
    monkeypatch.setenv("LS_TEST_LOG_BASE", str(tmp_path / "log"))


def test_state_surfaces_findings(tmp_path, monkeypatch):
    _isolate_dirs(tmp_path, monkeypatch)
    _stub_tree(tmp_path, monkeypatch)
    ok, _meta = backend.run_provision("audit")
    assert ok is True
    latest = backend.get_latest()
    assert latest["state"]["findings"] == FINDINGS_DOC["findings"]


def test_report_md_matches_script_path(tmp_path, monkeypatch):
    _isolate_dirs(tmp_path, monkeypatch)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    _stub_tree(tmp_path, monkeypatch)
    _ok, meta = backend.run_provision("audit")
    # RL-002 commit 2 (fix): report_md is now written under REPORT_DIR,
    # not just the script's user-home path. The file must exist.
    expected = os.path.join(str(tmp_path / "reports"), "latest.md")
    assert meta["artifacts"]["report_md"] == expected
    assert os.path.exists(expected)