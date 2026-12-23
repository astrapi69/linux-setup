"""Fix test for issue #8: CLI fix subcommand passes fix_id through.

RL-002 commit 2: flips the pin assertion to the correct behaviour —
run_provision("fix", profile=fix_id) appends --fix, so fix_id reaches
provision-security.sh. GREEN after the fix commit.
"""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_cli  # noqa: E402


def _isolate_dirs(tmp_path, monkeypatch):
    import linux_setup_backend as backend
    monkeypatch.setattr(backend, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(backend, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(backend, "STATE_DIR", str(tmp_path / "state"))


def test_cli_fix_passes_fix_id(tmp_path, monkeypatch):
    """Fixed: fix_id reaches provision-security.sh as --fix <fix_id>."""
    _isolate_dirs(tmp_path, monkeypatch)
    argv_file = tmp_path / "argv.txt"
    monkeypatch.setenv("LS_TEST_ARGV_FILE", str(argv_file))

    import linux_setup_backend as backend

    fake_backend = tmp_path / "backend" / "linux_setup_backend.py"
    fake_backend.parent.mkdir(parents=True, exist_ok=True)
    fake_backend.write_text("", encoding="utf-8")
    scripts = tmp_path / "scripts"
    scripts.mkdir(parents=True, exist_ok=True)
    stub = scripts / "provision-security.sh"
    # Like the real script, the stub records the outcome of the fix in its
    # run JSON; exit 0 alone does not say that a fix was applied.
    monkeypatch.setenv("LS_TEST_LOG_DIR", str(tmp_path / "log"))
    stub.write_text(
        "#!/usr/bin/env bash\n"
        'printf \'%s\\n\' "$@" > "$LS_TEST_ARGV_FILE"\n'
        'printf \'{"mode":"fix","fix_applied":"true"}\' '
        '> "$LS_TEST_LOG_DIR/provision-security_2026-01-01_000000.json"\n'
        "exit 0\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))

    monkeypatch.setattr(sys, "argv", ["linux-setup-cli", "fix", "ssh.password_auth_enabled"])
    try:
        linux_setup_cli.main()
    except SystemExit as exc:
        assert exc.code == 0

    argv = argv_file.read_text(encoding="utf-8").splitlines()
    # FIXED: fix_id reaches the script as --fix <fix_id>.
    assert "--fix" in argv, f"expected --fix in argv, got {argv}"
    assert "ssh.password_auth_enabled" in argv