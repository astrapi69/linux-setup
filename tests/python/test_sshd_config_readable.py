"""The SSH check of verify-security-json.sh when sshd -T prints nothing.

sshd -T prints the effective configuration only after the checks sshd runs
before it starts. One of them is that the privilege separation directory
exists (sshd.c, OpenSSH 9.6p1, lines 1981-2001), and the SSH service creates
that directory when it starts. So on a machine where the service has not run
yet, sshd -T ends with "Missing privilege separation directory: /run/sshd".
sshd -G prints the same configuration before those checks (sshd.c, OpenSSH
9.6p1, lines 1815-1816; added in OpenSSH 9.3, release notes of 9.3); an sshd
without it (OpenSSH 8.9) rejects the option and prints its usage (sshd.c,
OpenSSH 8.9p1, lines 900-908 and 1576-1577).

These tests pin what the check does today: an sshd that prints no
configuration with -T gives no SSH finding at all, and -G is not asked.
The check runs with a stub sshd first in PATH.
"""

import json
import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CHECK = REPO_ROOT / "scripts" / "verify-security-json.sh"

PRIVSEP_ERROR = "Missing privilege separation directory: /run/sshd"
# What an sshd without -G writes for it: getopt's complaint, then usage().
NO_G_ERROR = (
    "sshd: invalid option -- 'G'\n"
    "OpenSSH_8.9p1 Ubuntu-3ubuntu0.18, OpenSSL 3.0.2 15 Mar 2022\n"
    "usage: sshd [-46DdeiqTt] [-C connection_spec] [-c host_cert_file]\n"
)
# The four keys of the baseline, password login on.
PASSWORD_LOGIN_ON = ("permitrootlogin no\npasswordauthentication yes\n"
                     "maxauthtries 3\nx11forwarding no\n")

# The stub answers -T and -G from files: <flag>.out is printed with exit 0;
# without it, <flag>.err goes to stderr and the exit status is <flag>.rc
# (255 without the file, the status of sshd's fatal()).
STUB_SSHD = """#!/usr/bin/env bash
dir="$(dirname -- "$0")"
case "$1" in
  -T) f=T ;;
  -G) f=G ;;
  *) exit 0 ;;
esac
printf '%s\\n' "$*" >> "$dir/calls"
if [ -f "$dir/$f.out" ]; then cat "$dir/$f.out"; exit 0; fi
if [ -f "$dir/$f.err" ]; then cat "$dir/$f.err" >&2; fi
exit "$(cat "$dir/$f.rc" 2>/dev/null || echo 255)"
"""


def _stub(tmp_path, *, t_out=None, t_err=None, g_out=None, g_err=None, g_rc=None):
    stub = tmp_path / "stub"
    stub.mkdir()
    sshd = stub / "sshd"
    sshd.write_text(STUB_SSHD, encoding="utf-8")
    sshd.chmod(0o755)
    for name, text in (("T.out", t_out), ("T.err", t_err), ("G.out", g_out),
                       ("G.err", g_err), ("G.rc", g_rc)):
        if text is not None:
            (stub / name).write_text(text, encoding="utf-8")
    return stub


def _run_check(tmp_path, path):
    """Run the check with PATH; return its result, its document and its
    findings of source ssh by id."""
    out = tmp_path / "report.json"
    env = dict(os.environ)
    env["PATH"] = path
    env["LS_DEFAULTS_FILE"] = str(tmp_path / "no-defaults")
    env.pop("LS_PROFILE", None)
    result = subprocess.run(
        ["bash", str(CHECK), "--json-out", str(out)],
        capture_output=True, text=True, timeout=120, env=env,
    )
    doc = json.loads(out.read_text(encoding="utf-8"))
    ssh = {f["id"]: f for f in doc["findings"] if f.get("source") == "ssh"}
    return result, doc, ssh


def _with_stub(tmp_path, **answers):
    stub = _stub(tmp_path, **answers)
    result, doc, ssh = _run_check(tmp_path, f"{stub}{os.pathsep}{os.environ.get('PATH', '')}")
    calls = (stub / "calls").read_text(encoding="utf-8").splitlines() if (stub / "calls").exists() else []
    return result, doc, ssh, calls


def test_no_ssh_finding_when_sshd_prints_no_configuration(tmp_path):
    result, _, ssh, calls = _with_stub(tmp_path, t_err=PRIVSEP_ERROR + "\n", g_err=PRIVSEP_ERROR + "\n")
    assert result.returncode in (0, 1), result.stderr
    assert ssh == {}
    assert "sshd -T produced no output; skipping SSH baseline check" in result.stdout
    assert calls == ["-T"]


def test_the_configuration_sshd_G_prints_is_not_read(tmp_path):
    result, _, ssh, calls = _with_stub(tmp_path, t_err=PRIVSEP_ERROR + "\n", g_out=PASSWORD_LOGIN_ON)
    assert result.returncode in (0, 1), result.stderr
    assert ssh == {}
    assert calls == ["-T"]


def test_an_sshd_without_G_gives_no_ssh_finding(tmp_path):
    result, _, ssh, _ = _with_stub(tmp_path, t_err=PRIVSEP_ERROR + "\n", g_err=NO_G_ERROR, g_rc="1")
    assert result.returncode in (0, 1), result.stderr
    assert ssh == {}


def test_no_ssh_server_is_nothing_to_check(tmp_path):
    # PATH without any directory that holds an sshd.
    dirs = [d for d in os.environ.get("PATH", "").split(os.pathsep)
            if d and not (Path(d) / "sshd").exists()]
    result, _, ssh = _run_check(tmp_path, os.pathsep.join(dirs))
    assert result.returncode in (0, 1), result.stderr
    assert ssh == {}
    assert "sshd not found; skipping SSH baseline check" in result.stdout
