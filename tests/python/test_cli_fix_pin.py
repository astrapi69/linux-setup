"""Pin test for issue #8: CLI fix subcommand ignores fix_id.

RL-002 commit 1: pins today's (defective) behaviour — run_provision("fix",
profile="") never appends --fix, so fix_id never reaches the script.
This test asserts the defective behaviour and is GREEN on today's code.
The fix commit flips it to assert the correct behaviour.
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


def test_pin_cli_fix_ignores_fix_id(tmp_path, monkeypatch):
    """Today: fix_id is ignored, argv to the script is just ['fix']."""
    _isolate_dirs(tmp_path, monkeypatch)
    argv_file = tmp_path / "argv.txt"
    monkeypatch.setenv("LS_TEST_ARGV_FILE", str(argv_file))

    # Point run_provision at a stub script that logs argv and exits 0.
    import linux_setup_backend as backend

    fake_backend = tmp_path / "backend" / "linux_setup_backend.py"
    fake_backend.parent.mkdir(parents=True, exist_ok=True)
    fake_backend.write_text("", encoding="utf-8")
    scripts = tmp_path / "scripts"
    scripts.mkdir(parents=True, exist_ok=True)
    stub = scripts / "provision-security.sh"
    stub.write_text(
        "#!/usr/bin/env bash\n"
        'printf \'%s\\n\' "$@" > "$LS_TEST_ARGV_FILE"\n'
        "exit 0\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))

    monkeypatch.setattr(sys, "argv", ["linux-setup-cli", "fix", "ssh.password_auth_enabled"])
    with __import__("contextlib").nullcontext():
        try:
            linux_setup_cli.main()
        except SystemExit as exc:
            assert exc.code == 0

    argv = argv_file.read_text(encoding="utf-8").splitlines()
    # PIN: today's defective behaviour — fix_id never reaches the script.
    assert argv == ["fix"], f"expected just ['fix'], got {argv}"