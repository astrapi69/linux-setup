"""Fix test for issue #8: CLI fix subcommand passes fix_id through.

RL-002 commit 2: flips the pin assertion to the correct behaviour —
run_provision("fix", profile=fix_id) appends --fix, so fix_id reaches
provision-security.sh. GREEN after the fix commit.
"""

import sys

from backend import linux_setup_cli


def _isolate_dirs(tmp_path, monkeypatch):
    from backend.storage import reports as report_store, runs as run_files, state as state_store
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))


def test_cli_fix_passes_fix_id(tmp_path, monkeypatch):
    """Fixed: fix_id reaches provision-security.sh as --fix <fix_id>."""
    _isolate_dirs(tmp_path, monkeypatch)
    argv_file = tmp_path / "argv.txt"
    monkeypatch.setenv("LS_TEST_ARGV_FILE", str(argv_file))

    from backend import services as backend

    fake_backend = tmp_path / "backend" / "services.py"
    fake_backend.parent.mkdir(parents=True, exist_ok=True)
    fake_backend.write_text("", encoding="utf-8")
    scripts = tmp_path / "scripts"
    scripts.mkdir(parents=True, exist_ok=True)
    stub = scripts / "provision-security.sh"
    # Like the real script, the stub records the outcome of the fix in its
    # run JSON, under the stamp the backend hands it; exit 0 alone does not
    # say that a fix was applied.
    monkeypatch.setenv("LS_TEST_LOG_DIR", str(tmp_path / "log"))
    stub.write_text(
        "#!/usr/bin/env bash\n"
        'printf \'%s\\n\' "$@" > "$LS_TEST_ARGV_FILE"\n'
        'printf \'{"mode":"fix","fix_applied":"true"}\' '
        '> "$LS_TEST_LOG_DIR/provision-security_$LS_RUN_STAMP.json"\n'
        "exit 0\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))

    monkeypatch.setattr(sys, "argv", ["linux-setup-cli", "fix", "ssh.password_auth_enabled", "--yes"])
    try:
        linux_setup_cli.main()
    except SystemExit as exc:
        assert exc.code == 0

    argv = argv_file.read_text(encoding="utf-8").splitlines()
    # FIXED: fix_id reaches the script as --fix <fix_id>.
    assert "--fix" in argv, f"expected --fix in argv, got {argv}"
    assert "ssh.password_auth_enabled" in argv