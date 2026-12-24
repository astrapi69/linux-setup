"""scripts/check-ssh-key-login.sh: can a user log in over SSH with a key?

harden applies the SSH baseline (PasswordAuthentication no, PermitRootLogin
no) only when this script says yes for the invoking user; in doubt it says
no or cannot tell, and harden leaves SSH as it is. What counts follows
OpenSSH 10.2p1: sshd(8) (AUTHORIZED_KEYS FILE FORMAT), sshd_config(5) and
its sources auth.c (allowed_user, expand_authorized_keys), auth2-pubkey.c,
auth2-pubkeyfile.c and misc.c (safe_path).

The tests run the script as it is, as the user who runs the tests, with two
stand-ins first in PATH: sshd, whose -T prints the effective configuration
of tests/bats/fixtures/sshd-T-key-login.txt or a variation of it, and
getent, which answers for accounts whose home is a temporary directory. The
keys are made at test time with ssh-keygen.
"""

import grp
import os
import pwd
import shutil
import subprocess
from pathlib import Path

import pytest

from script_producers import REPO_ROOT, SCRIPTS

CHECK = SCRIPTS / "check-ssh-key-login.sh"
FIXTURE = REPO_ROOT / "tests" / "bats" / "fixtures" / "sshd-T-key-login.txt"

USER = pwd.getpwuid(os.getuid()).pw_name
UID = os.getuid()
GID = os.getgid()
GROUP = grp.getgrgid(GID).gr_name

# getent passwd -- NAME answers from the test's passwd file; anything else
# goes to the real getent.
GETENT = """#!/usr/bin/env bash
if [ "$#" -eq 3 ] && [ "$1" = passwd ] && [ "$2" = -- ]; then
  while IFS= read -r line; do
    if [ "${line%%:*}" = "$3" ]; then
      printf '%s\\n' "$line"
      exit 0
    fi
  done < '@PASSWD@'
  exit 2
fi
exec /usr/bin/getent "$@"
"""

# sshd logs its arguments and prints the configuration of the test.
SSHD = """#!/usr/bin/env bash
printf '%s\\n' "$*" >> '@CALLS@'
cat '@OUTPUT@'
exit @RC@
"""


def _fixture():
    """The effective configuration of the fixture, keyword -> value."""
    config = {}
    for line in FIXTURE.read_text(encoding="utf-8").splitlines():
        keyword, _, value = line.partition(" ")
        config[keyword] = value
    return config


@pytest.fixture(scope="module")
def keys(tmp_path_factory):
    """Public keys made for these tests: type -> the line of its .pub file."""
    assert shutil.which("ssh-keygen"), "ssh-keygen is needed to make the test keys"
    where = tmp_path_factory.mktemp("keys")
    made = {}
    for kind, extra in (("ed25519", []), ("rsa", ["-b", "2048"])):
        path = where / f"id_{kind}"
        subprocess.run(["ssh-keygen", "-q", "-t", kind, *extra, "-N", "", "-C", f"test-{kind}",
                        "-f", str(path)], check=True, timeout=120)
        made[kind] = Path(f"{path}.pub").read_text(encoding="utf-8").strip()
    return made


class Machine:
    """The machine as the script sees it: the accounts getent knows, the
    configuration sshd -T prints, and homes below tmp_path."""

    def __init__(self, tmp_path):
        self.tmp = tmp_path
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        self.calls = tmp_path / "sshd-calls.log"
        self.calls.write_text("", encoding="utf-8")
        self.config = _fixture()
        self.extra = []
        self.sshd_output = None
        self.sshd_exit = 0
        self.accounts = {}
        self.home = self.account(USER)

    def account(self, name, uid=UID, gid=GID, shell="/bin/bash", home=None):
        """Add an account and make its home (mode 0755); returns the home."""
        if home is None:
            home = self.tmp / f"home-{name}"
            home.mkdir()
            home.chmod(0o755)
        self.accounts[name] = f"{name}:x:{uid}:{gid}::{home}:{shell}"
        return home

    def add_key(self, line, name=".ssh/authorized_keys", home=None):
        """Append a line to a key file below the home, the directory 0700
        and the file 0600 as ssh-copy-id leaves them; returns its path."""
        path = (home or self.home) / name
        path.parent.mkdir(exist_ok=True)
        path.parent.chmod(0o700)
        with path.open("a", encoding="utf-8") as f:
            f.write(line + "\n")
        path.chmod(0o600)
        return path

    def run(self, *args, env=None, sshd=True):
        passwd = self.tmp / "passwd"
        passwd.write_text("".join(f"{line}\n" for line in self.accounts.values()),
                          encoding="utf-8")
        getent = self.bin / "getent"
        getent.write_text(GETENT.replace("@PASSWD@", str(passwd)), encoding="utf-8")
        getent.chmod(0o755)
        stub = self.bin / "sshd"
        path = os.environ["PATH"].split(os.pathsep)
        if sshd:
            output = self.tmp / "sshd-T.txt"
            text = self.sshd_output
            if text is None:
                text = "".join(f"{k} {v}\n" for k, v in self.config.items())
                text += "".join(f"{line}\n" for line in self.extra)
            output.write_text(text, encoding="utf-8")
            stub.write_text(SSHD.replace("@CALLS@", str(self.calls))
                            .replace("@OUTPUT@", str(output))
                            .replace("@RC@", str(self.sshd_exit)), encoding="utf-8")
            stub.chmod(0o755)
        else:
            if stub.exists():
                stub.unlink()
            path = [d for d in path if d and not os.access(os.path.join(d, "sshd"), os.X_OK)]
        environment = {k: v for k, v in os.environ.items() if k != "SUDO_USER"}
        environment["PATH"] = os.pathsep.join([str(self.bin), *path])
        environment.update(env or {})
        proc = subprocess.run(["bash", str(CHECK), *args], env=environment,
                              capture_output=True, text=True, timeout=120)
        return proc.returncode, proc.stdout, proc.stderr


def _no_key(machine, note=""):
    h = machine.home
    return f"no: {USER} has no usable public key in {h}/.ssh/authorized_keys, {h}/.ssh/authorized_keys2{note}\n"


# --- the answer ---------------------------------------------------------------

def test_a_user_with_a_key_in_authorized_keys_can_log_in(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    # sshd -T -C prints the configuration that applies to this user (sshd(8)).
    assert m.calls.read_text(encoding="utf-8").splitlines() == [f"-T -C user={USER}"]


@pytest.mark.parametrize("args", [
    ["a", "b"], [""], ["-h"], ["--"], ["two words"], ["a:b"], ["a/b"], ["a,b"],
], ids=["two-arguments", "empty", "option", "double-dash", "space", "colon", "slash", "comma"])
def test_a_usage_error_exits_2_with_nothing_on_standard_output(tmp_path, args):
    rc, out, err = Machine(tmp_path).run(*args)
    assert (rc, out) == (2, "")
    assert err.startswith("Usage: check-ssh-key-login.sh [USER]\n")


# --- which user ---------------------------------------------------------------

def test_without_an_argument_it_checks_the_user_sudo_names(tmp_path, keys):
    m = Machine(tmp_path)
    home = m.account("lsinvoker")
    path = m.add_key(keys["ed25519"], home=home)
    rc, out, _ = m.run(env={"SUDO_USER": "lsinvoker"})
    assert (rc, out) == (0, f"yes: lsinvoker can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("sudo_user", [None, "root", "lsnosuchuser", "lsroot"],
                         ids=["unset", "root", "no-account", "uid-0"])
def test_without_an_argument_and_without_a_valid_sudo_user_it_checks_the_caller(tmp_path, keys, sudo_user):
    m = Machine(tmp_path)
    m.account("lsroot", uid=0, gid=0)
    path = m.add_key(keys["ed25519"])
    rc, out, _ = m.run(env={"SUDO_USER": sudo_user} if sudo_user else {})
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


# --- the account --------------------------------------------------------------

def test_an_account_that_does_not_exist(tmp_path):
    rc, out, _ = Machine(tmp_path).run("lsnosuchuser")
    assert (rc, out) == (1, "no: there is no account named lsnosuchuser\n")


def test_root_cannot_log_in_once_the_baseline_is_applied(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"], home=m.account("lsroot", uid=0, gid=0))
    rc, out, _ = m.run("lsroot")
    assert (rc, out) == (
        1, "no: lsroot has uid 0, and the SSH baseline switches root login off (PermitRootLogin no)\n")


def test_a_home_that_is_not_a_directory(tmp_path, keys):
    m = Machine(tmp_path)
    missing = tmp_path / "no-home"
    m.account("lshomeless", home=missing)
    rc, out, _ = m.run("lshomeless")
    assert (rc, out) == (1, f"no: the home {missing} of lshomeless is not a directory\n")


@pytest.mark.parametrize("shell, why", [
    ("/usr/sbin/nologin", "the login shell of lsuser is /usr/sbin/nologin, which refuses a login"),
    ("/bin/false", "the login shell of lsuser is /bin/false, which refuses a login"),
    ("/nonexistent/shell", "the login shell /nonexistent/shell of lsuser is not a file"),
], ids=["nologin", "false", "missing"])
def test_a_login_shell_that_refuses_a_login(tmp_path, keys, shell, why):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"], home=m.account("lsuser", shell=shell))
    rc, out, _ = m.run("lsuser")
    assert (rc, out) == (1, f"no: {why}\n")


def test_a_login_shell_without_an_execute_bit(tmp_path, keys):
    m = Machine(tmp_path)
    shell = tmp_path / "shell"
    shell.write_text("#!/bin/sh\n", encoding="utf-8")
    shell.chmod(0o644)
    m.add_key(keys["ed25519"], home=m.account("lsuser", shell=shell))
    rc, out, _ = m.run("lsuser")
    assert (rc, out) == (1, f"no: the login shell {shell} of lsuser is not executable\n")


def test_an_empty_shell_field_is_bin_sh(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"], home=m.account("lsuser", shell=""))
    rc, out, _ = m.run("lsuser")
    assert (rc, out) == (0, f"yes: lsuser can log in over SSH with a key from {path}\n")


# --- sshd and its configuration ------------------------------------------------

def test_without_an_ssh_server(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    rc, out, _ = m.run(USER, sshd=False)
    assert (rc, out) == (1, "no: no SSH server is installed here (sshd not found)\n")


def test_when_sshd_T_fails(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_output, m.sshd_exit = "", 255
    rc, out, _ = m.run(USER)
    assert (rc, out) == (
        1, f"cannot tell: sshd -T -C user={USER} failed (it needs root and a valid configuration)\n")


def test_when_sshd_T_prints_nothing(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_output = ""
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: sshd -T -C user={USER} printed nothing\n")


@pytest.mark.parametrize("keyword", [
    "pubkeyauthentication", "authenticationmethods", "authorizedkeysfile",
    "authorizedkeyscommand", "trustedusercakeys", "strictmodes",
    "pubkeyacceptedalgorithms", "forcecommand", "chrootdirectory",
])
def test_a_keyword_sshd_T_does_not_report(tmp_path, keys, keyword):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    del m.config[keyword]
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: sshd -T -C user={USER} did not report {keyword}\n")


def test_public_key_authentication_switched_off(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["pubkeyauthentication"] = "no"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"no: PubkeyAuthentication is no for {USER}\n")


@pytest.mark.parametrize("methods, rc_expected, out_expected", [
    ("publickey", 0, "yes: "),
    ("publickey,password publickey", 0, "yes: "),
    ("publickey,password", 1,
     "cannot tell: AuthenticationMethods publickey,password asks for more than a key\n"),
    ("password publickey,keyboard-interactive", 1,
     "cannot tell: AuthenticationMethods password publickey,keyboard-interactive asks for more than a key\n"),
], ids=["key", "key-alone-in-one-list", "key-and-password", "no-list-of-a-key-alone"])
def test_authentication_methods(tmp_path, keys, methods, rc_expected, out_expected):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["authenticationmethods"] = methods
    rc, out, _ = m.run(USER)
    assert rc == rc_expected
    assert out.startswith(out_expected) if out_expected == "yes: " else out == out_expected


@pytest.mark.parametrize("keyword, value, why", [
    ("forcecommand", "internal-sftp",
     f"ForceCommand internal-sftp runs for {USER} instead of a login shell"),
    ("chrootdirectory", "/srv/%u",
     f"ChrootDirectory /srv/%u applies to {USER}; this check does not look into it"),
], ids=["force-command", "chroot"])
def test_a_login_that_is_not_a_shell_here(tmp_path, keys, keyword, value, why):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config[keyword] = value
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {why}\n")


# --- DenyUsers, AllowUsers, DenyGroups, AllowGroups ------------------------------

@pytest.mark.parametrize("lines, expected", [
    ([f"allowusers {USER}"], "yes"),
    (["allowusers lsother", f"allowusers {USER}"], "yes"),
    (["allowusers lsother"], f"no: AllowUsers does not list {USER} or one of its groups"),
    (["allowusers ls*"], "cannot tell: AllowUsers holds ls*, a pattern this check does not evaluate"),
    ([f"allowusers {USER}@192.0.2.1"],
     f"cannot tell: AllowUsers holds {USER}@192.0.2.1, a pattern this check does not evaluate"),
    ([f"denyusers {USER}"], f"no: DenyUsers lists {USER} or one of its groups"),
    (["denyusers ls*"], "cannot tell: DenyUsers holds ls*, a pattern this check does not evaluate"),
    ([f"denyusers {USER}", "allowusers *"], f"no: DenyUsers lists {USER} or one of its groups"),
    (["denyusers ls*", "allowusers lsother"], f"no: AllowUsers does not list {USER} or one of its groups"),
    ([f"allowgroups {GROUP}"], "yes"),
    (["allowgroups lsnosuchgroup"], f"no: AllowGroups does not list {USER} or one of its groups"),
    ([f"denygroups {GROUP}"], f"no: DenyGroups lists {USER} or one of its groups"),
    (["denygroups ls*"], "cannot tell: DenyGroups holds ls*, a pattern this check does not evaluate"),
], ids=["allowed", "allowed-among-others", "not-allowed", "allow-pattern", "allow-user-at-host",
        "denied", "deny-pattern", "denied-and-allow-pattern", "deny-pattern-and-not-allowed",
        "group-allowed", "group-not-allowed", "group-denied", "deny-group-pattern"])
def test_the_lists_of_users_and_groups(tmp_path, keys, lines, expected):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.extra = lines
    rc, out, _ = m.run(USER)
    if expected == "yes":
        assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {m.home}/.ssh/authorized_keys\n")
    else:
        assert (rc, out) == (1, expected + "\n")


# --- the key files ----------------------------------------------------------------

def test_no_key_file(tmp_path):
    m = Machine(tmp_path)
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))


def test_a_key_in_the_second_file(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"], name=".ssh/authorized_keys2")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("entry, name", [
    ("%h/.ssh/keys_%u", f".ssh/keys_{USER}"),
    (".ssh/keys_%U", f".ssh/keys_{UID}"),
    (".ssh/keys%%", ".ssh/keys%"),
], ids=["home-and-user", "uid", "percent"])
def test_the_tokens_of_authorized_keys_file(tmp_path, keys, entry, name):
    m = Machine(tmp_path)
    m.config["authorizedkeysfile"] = entry
    path = m.add_key(keys["ed25519"], name=name)
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


def test_a_key_file_outside_the_home(tmp_path, keys):
    m = Machine(tmp_path)
    m.config["strictmodes"] = "no"
    directory = tmp_path / "keys"
    directory.mkdir()
    (directory / USER).write_text(keys["ed25519"] + "\n", encoding="utf-8")
    m.config["authorizedkeysfile"] = f"{directory}/%u"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {directory}/{USER}\n")


def test_authorized_keys_file_none(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["authorizedkeysfile"] = "none"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"no: AuthorizedKeysFile names no file for {USER}\n")


@pytest.mark.parametrize("entry, source", [
    (".ssh/keys_%x", "AuthorizedKeysFile .ssh/keys_%x, with a token this check does not know"),
    (".ssh/keys_*", "AuthorizedKeysFile .ssh/keys_*, a wildcard this check does not expand"),
], ids=["unknown-token", "wildcard"])
def test_a_key_file_it_cannot_name(tmp_path, keys, entry, source):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["authorizedkeysfile"] = entry
    rc, out, _ = m.run(USER)
    assert (rc, out) == (
        1, f"cannot tell: AuthorizedKeysFile names no file for {USER}, and keys may come from {source}\n")


@pytest.mark.parametrize("keyword, value, source", [
    ("authorizedkeyscommand", "/usr/local/bin/keys %u",
     "AuthorizedKeysCommand /usr/local/bin/keys %u, which this check does not run"),
    ("trustedusercakeys", "/etc/ssh/user_ca.pub",
     "TrustedUserCAKeys /etc/ssh/user_ca.pub, certificates this check does not evaluate"),
], ids=["command", "certificates"])
def test_keys_that_may_come_from_elsewhere(tmp_path, keys, keyword, value, source):
    m = Machine(tmp_path)
    m.config[keyword] = value
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {_no_key(m).removeprefix('no: ').rstrip()}, and keys may come from {source}\n")
    # A key in a file decides: the other sources are not needed.
    path = m.add_key(keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


# --- the lines of a key file --------------------------------------------------------

RESTRICTED = (" (keys with options that restrict the login, such as command= or from=, "
              "do not count)")


@pytest.mark.parametrize("options", [
    'command="/bin/true" ', 'from="192.0.2.0/24" ', "restrict ", "no-pty ",
    'expiry-time="20300101" ', "cert-authority ", "restrict,pty ", 'environment="LANG=C" ',
    'permitopen="localhost:80" ', 'principals="someone" ', "verify-required ",
    "no-agent-forwarding,no-pty ", 'tunnel="0" ',
])
def test_a_key_with_options_that_restrict_the_login_does_not_count(tmp_path, keys, options):
    m = Machine(tmp_path)
    m.add_key(options + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m, RESTRICTED))


@pytest.mark.parametrize("options", [
    "no-agent-forwarding ", "no-agent-forwarding,no-port-forwarding,no-X11-forwarding,no-user-rc ",
    "No-Agent-Forwarding ", "agent-forwarding,port-forwarding,x11-forwarding,user-rc,pty ",
    "no-touch-required ",
])
def test_a_key_with_options_that_leave_the_login_as_it_is_counts(tmp_path, keys, options):
    m = Machine(tmp_path)
    path = m.add_key(options + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


def test_one_usable_line_among_others_is_enough(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key("# a comment")
    m.add_key("")
    m.add_key('command="/bin/true" ' + keys["rsa"])
    m.add_key("ssh-ed25519 AAAAnotakey")
    path = m.add_key("   " + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("lines", [
    ["# only a comment", ""], ["ssh-ed25519 AAAAnotakey"], ["not a key at all"],
], ids=["comments", "broken-key", "text"])
def test_lines_that_are_no_key(tmp_path, lines):
    m = Machine(tmp_path)
    for line in lines:
        m.add_key(line)
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))


def test_a_key_type_the_server_does_not_accept(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["pubkeyacceptedalgorithms"] = "rsa-sha2-512,rsa-sha2-256"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m, " (PubkeyAcceptedAlgorithms does not accept ssh-ed25519)"))


def test_an_rsa_key_signs_with_rsa_sha2(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["rsa"])
    m.config["pubkeyacceptedalgorithms"] = "ssh-ed25519,rsa-sha2-512"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


# --- StrictModes and reading as the user ----------------------------------------------

@pytest.mark.parametrize("where, mode", [
    ("file", 0o620), ("file", 0o602), (".ssh", 0o770), ("home", 0o775),
], ids=["file-group-writable", "file-world-writable", "ssh-dir-group-writable",
        "home-group-writable"])
def test_strict_modes_refuse_what_others_can_write(tmp_path, keys, where, mode):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    target = {"file": path, ".ssh": path.parent, "home": m.home}[where]
    target.chmod(mode)
    rc, out, _ = m.run(USER)
    assert rc == 1
    assert out.startswith(f"no: {USER} has no usable public key in ")
    assert "StrictModes refuses it: bad ownership or modes for " in out
    # With StrictModes no, sshd reads it.
    m.config["strictmodes"] = "no"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


def test_a_key_file_the_user_cannot_read(tmp_path, keys):
    if os.geteuid() == 0:
        pytest.skip("root reads a file without permission")
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    path.chmod(0o000)
    rc, out, _ = m.run(USER)
    path.chmod(0o600)
    assert (rc, out) == (1, _no_key(m, f" ({USER} cannot read {path})"))


# --- what the script relies on ------------------------------------------------------

def test_ssh_keygen_reads_an_authorized_keys_line_from_standard_input(keys):
    """ssh-keygen -l -f - reads authorized_keys lines, options included, and
    fails on input that holds no public key (ssh-keygen.c, do_fingerprint)."""
    line = "no-agent-forwarding " + keys["ed25519"]
    proc = subprocess.run(["ssh-keygen", "-l", "-f", "-"], input=line + "\n",
                          capture_output=True, text=True, timeout=60)
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.rstrip().endswith("test-ed25519 (ED25519)")
    proc = subprocess.run(["ssh-keygen", "-l", "-f", "-"], input="ssh-ed25519 AAAAnotakey\n",
                          capture_output=True, text=True, timeout=60)
    assert proc.returncode != 0
