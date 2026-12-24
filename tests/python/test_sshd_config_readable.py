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

The reader, sshd_effective_config in common.sh, asks sshd -T, then sshd -G,
and keeps the first line sshd -T wrote to standard error. The check reads
the configuration through it; when sshd prints none, the SSH server is the
finding ssh.config_unreadable instead of a skipped check. Both run with a
stub sshd first in PATH.
"""

import json
import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CHECK = REPO_ROOT / "scripts" / "verify-security-json.sh"
COMMON = REPO_ROOT / "scripts" / "common.sh"

PRIVSEP_ERROR = "Missing privilege separation directory: /run/sshd"
# What an sshd without -G writes for it: getopt's complaint, then usage().
NO_G_ERROR = (
    "sshd: invalid option -- 'G'\n"
    "OpenSSH_8.9p1 Ubuntu-3ubuntu0.18, OpenSSL 3.0.2 15 Mar 2022\n"
    "usage: sshd [-46DdeiqTt] [-C connection_spec] [-c host_cert_file]\n"
)
# What sshd writes for a configuration it cannot parse; -G parses it too.
BAD_OPTION_ERROR = "/etc/ssh/sshd_config: line 1: Bad configuration option: Nonsense"
TERMINATING_ERROR = "/etc/ssh/sshd_config: terminating, 1 bad configuration options"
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

# Calls the reader and prints its status, the variables it sets and the
# configuration, in that order.
READER = """source "$1"
rc=0
sshd_effective_config || rc=$?
printf 'rc=%s\\nfrom=%s\\nerror=%s\\n' "$rc" "$SSHD_CONFIG_FROM" "$SSHD_CONFIG_ERROR"
printf '%s' "$SSHD_CONFIG"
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


def _calls(stub):
    calls = stub / "calls"
    return calls.read_text(encoding="utf-8").splitlines() if calls.exists() else []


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
    return result, doc, ssh, _calls(stub)


def _read(tmp_path, **answers):
    """Call sshd_effective_config with the stub; return its status, the
    command that printed the configuration, the error line, the
    configuration and the calls of the stub."""
    stub = _stub(tmp_path, **answers)
    env = dict(os.environ)
    env["PATH"] = f"{stub}{os.pathsep}{env.get('PATH', '')}"
    result = subprocess.run(
        ["bash", "-c", READER, "reader", str(COMMON)],
        capture_output=True, text=True, timeout=60, env=env,
    )
    assert result.returncode == 0, result.stderr
    rc, source, error, config = result.stdout.split("\n", 3)
    return (int(rc.removeprefix("rc=")), source.removeprefix("from="),
            error.removeprefix("error="), config, _calls(stub))


def _unreadable(said):
    return {
        "id": "ssh.config_unreadable",
        "title": f"The SSH baseline was not checked: sshd printed no configuration ({said})",
        "detail": ("The check asked sshd for its effective configuration with sshd -T, then "
                   "with sshd -G, and neither printed one. sshd -T said: \"" + said + "\". "
                   "Without the configuration the check cannot tell whether password login "
                   "or root login over SSH is allowed. Run sudo sshd -t to see the reason. "
                   "On Debian and Ubuntu, sshd -t and sshd -T need the directory /run/sshd, "
                   "which the SSH service creates when it starts and harden creates too "
                   "(until the next reboot, which empties /run): after the SSH service has "
                   "started once, or after a harden run, the check can read the "
                   "configuration. sshd -G does not need that directory, but only OpenSSH "
                   "9.3 and later have it."),
        "severity": "high",
        "status": "unfixed",
        "source": "ssh",
    }


# --- the reader


def test_the_reader_takes_what_sshd_T_prints(tmp_path):
    rc, source, error, config, calls = _read(tmp_path, t_out=PASSWORD_LOGIN_ON,
                                             g_out="port 2222\n")
    assert rc == 0
    assert source == "sshd -T"
    assert error == ""
    assert config == PASSWORD_LOGIN_ON.rstrip("\n")
    assert calls == ["-T"]


def test_the_reader_takes_what_sshd_G_prints_when_sshd_T_prints_nothing(tmp_path):
    rc, source, error, config, calls = _read(tmp_path, t_err=PRIVSEP_ERROR + "\n",
                                             g_out=PASSWORD_LOGIN_ON)
    assert rc == 0
    assert source == "sshd -G"
    assert error == PRIVSEP_ERROR
    assert config == PASSWORD_LOGIN_ON.rstrip("\n")
    assert calls == ["-T", "-T", "-G"]


def test_the_reader_keeps_the_first_line_sshd_T_wrote(tmp_path):
    rc, source, error, config, _ = _read(
        tmp_path, t_err=BAD_OPTION_ERROR + "\n" + TERMINATING_ERROR + "\n",
        g_err=BAD_OPTION_ERROR + "\n" + TERMINATING_ERROR + "\n")
    assert rc == 1
    assert source == ""
    assert error == BAD_OPTION_ERROR
    assert config == ""


def test_the_reader_fails_when_an_sshd_without_G_prints_nothing(tmp_path):
    rc, source, error, config, calls = _read(tmp_path, t_err=PRIVSEP_ERROR + "\n",
                                             g_err=NO_G_ERROR, g_rc="1")
    assert rc == 1
    assert source == ""
    assert error == PRIVSEP_ERROR
    assert config == ""
    assert calls == ["-T", "-T", "-G"]


def test_the_reader_has_no_message_when_sshd_T_wrote_none(tmp_path):
    rc, _, error, _, _ = _read(tmp_path)
    assert rc == 1
    assert error == ""


# --- the check


def test_an_sshd_that_prints_no_configuration_is_a_finding(tmp_path):
    result, _, ssh, calls = _with_stub(
        tmp_path, t_err=BAD_OPTION_ERROR + "\n" + TERMINATING_ERROR + "\n",
        g_err=BAD_OPTION_ERROR + "\n" + TERMINATING_ERROR + "\n")
    assert result.returncode == 1, result.stderr
    assert ssh == {"ssh.config_unreadable": _unreadable(BAD_OPTION_ERROR)}
    assert "the SSH baseline was not checked" in result.stdout
    assert calls == ["-T", "-T", "-G"]


def test_the_configuration_sshd_G_prints_is_checked(tmp_path):
    result, _, ssh, calls = _with_stub(tmp_path, t_err=PRIVSEP_ERROR + "\n", g_out=PASSWORD_LOGIN_ON)
    assert result.returncode == 1, result.stderr
    assert set(ssh) == {"ssh.password_auth_enabled"}
    assert f"sshd -T printed no configuration ({PRIVSEP_ERROR}); read with sshd -G" in result.stdout
    assert calls == ["-T", "-T", "-G"]


def test_an_sshd_without_G_gives_the_finding_with_the_message_of_sshd_T(tmp_path):
    result, _, ssh, _ = _with_stub(tmp_path, t_err=PRIVSEP_ERROR + "\n", g_err=NO_G_ERROR, g_rc="1")
    assert result.returncode == 1, result.stderr
    assert ssh == {"ssh.config_unreadable": _unreadable(PRIVSEP_ERROR)}


def test_no_message_is_said_as_such(tmp_path):
    _, _, ssh, _ = _with_stub(tmp_path)
    assert ssh == {"ssh.config_unreadable": _unreadable("no message")}


def test_no_ssh_server_is_nothing_to_check(tmp_path):
    # PATH without any directory that holds an sshd.
    dirs = [d for d in os.environ.get("PATH", "").split(os.pathsep)
            if d and not (Path(d) / "sshd").exists()]
    result, _, ssh = _run_check(tmp_path, os.pathsep.join(dirs))
    assert result.returncode in (0, 1), result.stderr
    assert ssh == {}
    assert "sshd not found; skipping SSH baseline check" in result.stdout
