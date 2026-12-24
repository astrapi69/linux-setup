"""scripts/check-ssh-key-login.sh: can a user log in over SSH with a key?

harden applies the SSH baseline (PasswordAuthentication no, PermitRootLogin
no) only when this script says yes for the invoking user. The script says
yes only in the plain case and "cannot tell" for what it does not evaluate,
and harden leaves SSH as it is then. What counts follows OpenSSH 10.2p1:
sshd(8) (AUTHORIZED_KEYS FILE FORMAT), sshd_config(5) and its sources auth.c
(allowed_user, expand_authorized_keys), auth2-pubkey.c, auth2-pubkeyfile.c,
misc.c (safe_path) and servconf.c (match_cfg_line).

The tests run the script as it is, as the user who runs the tests, with two
stand-ins first in PATH: sshd, whose -T prints the effective configuration
of tests/bats/fixtures/sshd-T-key-login.txt or a variation of it, and
getent, which answers for accounts whose home is a temporary directory.
LS_SSHD_CONFIG names an sshd_config below the temporary directory, for the
Match and Include lines the script reads itself. The keys are made at test
time with ssh-keygen. tests/bats/ssh_key_login.bats runs the script as root
for another account, which these tests cannot do.
"""

import base64
import grp
import os
import pwd
import shutil
import subprocess
import time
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

# systemctl show answers for the unit of the test as systemd does, and says
# that every other unit is not there.
SYSTEMCTL = """#!/usr/bin/env bash
if [ "$1" = show ]; then
  if [ "${@: -1}" = '@UNIT@' ]; then
    cat '@OUTPUT@'
  else
    printf 'LoadState=not-found\\n'
  fi
  exit 0
fi
exit 1
"""

# stat answers stat -f -c %T and stat -c %d for the directories of the test
# (each with everything below it) and hands every other call to the real
# stat.
STAT = """#!/usr/bin/env bash
if [ "$#" -eq 5 ] && [ "$1" = -f ] && [ "$2" = -c ] && [ "$3" = %T ] && [ "$4" = -- ]; then
  case "$5" in
@FSTYPES@
  esac
fi
if [ "$#" -eq 4 ] && [ "$1" = -c ] && [ "$2" = %d ] && [ "$3" = -- ]; then
  case "$4" in
@DEVICES@
  esac
fi
exec '@STAT@' "$@"
"""
REAL_STAT = shutil.which("stat")


def _fixture():
    """The effective configuration of the fixture, keyword -> value."""
    config = {}
    for line in FIXTURE.read_text(encoding="utf-8").splitlines():
        keyword, _, value = line.partition(" ")
        config[keyword] = value
    return config


def _ssh_string(data):
    """A string in the SSH wire format: its length, then its bytes."""
    return len(data).to_bytes(4, "big") + data


@pytest.fixture(scope="module")
def keys(tmp_path_factory):
    """Public key lines made for these tests: name -> line.

    ed25519 and rsa (2048 bits) are made by ssh-keygen; certificate is the
    certificate of the ed25519 key, signed by a CA made here; sk is a
    security key line (sk-ssh-ed25519@openssh.com) written out in the wire
    format, since making one needs the hardware."""
    assert shutil.which("ssh-keygen"), "ssh-keygen is needed to make the test keys"
    where = tmp_path_factory.mktemp("keys")
    made = {}
    for kind, extra in (("ed25519", []), ("rsa", ["-b", "2048"]), ("ca", [])):
        path = where / f"id_{kind}"
        key_type = "ed25519" if kind == "ca" else kind
        subprocess.run(["ssh-keygen", "-q", "-t", key_type, *extra, "-N", "", "-C", f"test-{kind}",
                        "-f", str(path)], check=True, timeout=120)
        made[kind] = Path(f"{path}.pub").read_text(encoding="utf-8").strip()
    subprocess.run(["ssh-keygen", "-q", "-s", str(where / "id_ca"), "-I", "test-certificate",
                    "-n", USER, str(where / "id_ed25519.pub")], check=True, timeout=120)
    made["certificate"] = (where / "id_ed25519-cert.pub").read_text(encoding="utf-8").strip()
    blob = (_ssh_string(b"sk-ssh-ed25519@openssh.com") + _ssh_string(bytes(range(32)))
            + _ssh_string(b"ssh:"))
    made["sk"] = f"sk-ssh-ed25519@openssh.com {base64.b64encode(blob).decode()} test-sk"
    return made


class Machine:
    """The machine as the script sees it: the accounts getent knows, the
    configuration sshd -T prints, the sshd_config the script reads for Match
    and Include lines, the unit systemd starts sshd with, and homes below
    tmp_path.

    The unit is ssh.service of openssh-server as systemctl show prints it:
    sshd -D $SSHD_OPTS, with an EnvironmentFile that leaves SSHD_OPTS
    empty. unit None: systemd has no SSH unit loaded.

    fs_types maps a directory to the file system type stat -f names for it
    and everything below it, fs_types_exact for the directory alone;
    mount_dir is a directory that, with everything below it, lies on a
    device of its own (stat -c %d)."""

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
        self.sshd_config = tmp_path / "etc-ssh" / "sshd_config"
        self.sshd_config.parent.mkdir()
        self.sshd_config.write_text("PubkeyAuthentication yes\n", encoding="utf-8")
        self.unit = "ssh.service"
        self.exec_start = "/usr/sbin/sshd -D $SSHD_OPTS"
        self.environment = ""
        self.default_ssh = tmp_path / "default-ssh"
        self.default_ssh.write_text("# Options to pass to sshd\nSSHD_OPTS=\n", encoding="utf-8")
        self.fs_types = {}
        self.fs_types_exact = {}
        self.mount_dir = None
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

    def run(self, *args, env=None, sshd=True, timeout=120):
        passwd = self.tmp / "passwd"
        passwd.write_text("".join(f"{line}\n" for line in self.accounts.values()),
                          encoding="utf-8")
        getent = self.bin / "getent"
        getent.write_text(GETENT.replace("@PASSWD@", str(passwd)), encoding="utf-8")
        getent.chmod(0o755)
        shown = self.tmp / "systemctl-show.txt"
        shown.write_text(
            "LoadState=loaded\n"
            f"ExecStart={{ path=/usr/sbin/sshd ; argv[]={self.exec_start} ; ignore_errors=no ; "
            "start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }\n"
            f"Environment={self.environment}\n"
            f"EnvironmentFiles={self.default_ssh} (ignore_errors=yes)\n", encoding="utf-8")
        systemctl = self.bin / "systemctl"
        systemctl.write_text(SYSTEMCTL.replace("@UNIT@", self.unit or "")
                             .replace("@OUTPUT@", str(shown)), encoding="utf-8")
        systemctl.chmod(0o755)
        stat = self.bin / "stat"
        if self.fs_types or self.fs_types_exact or self.mount_dir:
            fs_types = "".join(f"    '{d}') printf '%s\\n' '{t}'; exit 0 ;;\n"
                               for d, t in self.fs_types_exact.items())
            fs_types += "".join(f"    '{d}' | '{d}'/*) printf '%s\\n' '{t}'; exit 0 ;;\n"
                                for d, t in self.fs_types.items())
            devices = (f"    '{self.mount_dir}' | '{self.mount_dir}'/*) printf '4242\\n'; exit 0 ;;\n"
                       if self.mount_dir else "")
            stat.write_text(STAT.replace("@FSTYPES@", fs_types).replace("@DEVICES@", devices)
                            .replace("@STAT@", REAL_STAT), encoding="utf-8")
            stat.chmod(0o755)
        elif stat.exists():
            stat.unlink()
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
        environment["LS_SSHD_CONFIG"] = str(self.sshd_config)
        environment.update(env or {})
        proc = subprocess.run(["bash", str(CHECK), *args], env=environment,
                              capture_output=True, text=True, timeout=timeout)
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
    # sshd -T -C prints the configuration that applies to this user (sshd(8)),
    # and -f makes it read the sshd_config the check scans itself.
    assert m.calls.read_text(encoding="utf-8").splitlines() == [f"-T -C user={USER} -f {m.sshd_config}"]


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
    "pubkeyauthentication",
    "authenticationmethods",
    "authorizedkeysfile",
    "authorizedkeyscommand",
    "trustedusercakeys",
    "strictmodes",
    "pubkeyacceptedalgorithms",
    "forcecommand",
    "chrootdirectory",
    "revokedkeys",
    "pubkeyauthoptions",
    "permittty",
])
def test_a_keyword_sshd_T_does_not_report(tmp_path, keys, keyword):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    del m.config[keyword]
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: sshd -T -C user={USER} did not report {keyword}\n")


@pytest.mark.parametrize("keyword", ["requiredrsasize", "refuseconnection"])
def test_a_keyword_older_versions_of_sshd_do_not_know_may_be_missing(tmp_path, keys, keyword):
    """RequiredRSASize came with OpenSSH 9.1 and RefuseConnection with 10.0:
    without them sshd applies 1024 bits and accepts the connection."""
    m = Machine(tmp_path)
    path = m.add_key(keys["rsa"])
    del m.config[keyword]
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


def test_refuse_connection_ends_every_login(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["refuseconnection"] = "yes"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"no: RefuseConnection is yes for {USER}: sshd ends every connection\n")


@pytest.mark.parametrize("keyword, value, why", [
    ("revokedkeys",
     "/nonexistent/revoked",
     "RevokedKeys /nonexistent/revoked is set; this check does not read it"),
    ("usepam", "no",
     "UsePAM is no; without PAM sshd refuses a locked account, which this check does not look at"),
    ("usepam", None,
     "UsePAM is not reported; without PAM sshd refuses a locked account, which this check does not look at"),
    ("permittty", "no",
     f"PermitTTY is no for {USER}; this check does not count a login without a terminal"),
], ids=["revoked-keys-set", "without-pam", "built-without-pam", "no-terminal"])
def test_settings_the_check_does_not_evaluate(tmp_path, keys, keyword, value, why):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    if value is None:
        del m.config[keyword]
    else:
        m.config[keyword] = value
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {why}\n")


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
], ids=["only-a-key-method", "one-list-with-a-key-alone", "a-key-and-a-second-method",
        "no-list-with-a-key-alone"])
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


# --- Match blocks that sshd -T -C user= leaves out ---------------------------------

@pytest.mark.parametrize("text", [
    "Match User someone\n  PasswordAuthentication yes\n",
    "Match Group somegroup\n",
    "Match All\n",
    "match user=someone group=somegroup\n",
    "Match User someone # Address 192.0.2.0/24 is in a comment\n",
    "# Match Address 192.0.2.0/24\n",
    "Include sshd_config.d/*.conf\n",
    "Include /nonexistent/*.conf\n",
], ids=["user", "group", "all", "lower-case-with-equals", "comment-after", "commented-out",
        "include-without-files", "include-that-matches-nothing"])
def test_match_blocks_that_sshd_T_evaluates_leave_the_answer(tmp_path, keys, text):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    m.sshd_config.write_text(text, encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("text, criterion", [
    ("Match LocalPort 2222\n  AuthenticationMethods publickey,password\n", "LocalPort"),
    ("Match Address *,!192.168.0.0/16\n  PubkeyAuthentication no\n", "Address"),
    ("Match User someone Address 192.0.2.1\n", "Address"),
    ("Match LocalAddress 192.0.2.1\n", "LocalAddress"),
    ("Match Host *.example.org\n", "Host"),
    ("Match RDomain 1\n", "RDomain"),
    ("Match address=192.0.2.1\n", "address"),
    ("  match localport 2222\n", "localport"),
    ("Match Invalid-User\n", "Invalid-User"),
], ids=["local-port", "address", "user-and-address", "local-address", "host", "rdomain",
        "address-with-equals", "lower-case-indented", "invalid-user"])
def test_a_match_block_on_another_criterion_is_cannot_tell(tmp_path, keys, text, criterion):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_config.write_text("PasswordAuthentication yes\n" + text, encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (
        1, f"cannot tell: {m.sshd_config} holds Match {criterion}, a block sshd -T -C user= does not evaluate\n")


def test_a_match_block_in_an_included_file(tmp_path, keys):
    """Include lines nest, and a relative name is below the directory of
    sshd_config also in an included file (servconf.c prefixes SSHDIR, not
    the directory of the including file)."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    included = m.sshd_config.parent / "sshd_config.d"
    included.mkdir()
    (included / "10-plain.conf").write_text("X11Forwarding no\n", encoding="utf-8")
    (included / "50-local.conf").write_text("Include deeper/*.conf\n", encoding="utf-8")
    (m.sshd_config.parent / "deeper").mkdir()
    deep = m.sshd_config.parent / "deeper" / "port.conf"
    deep.write_text("Match LocalPort 2222\n", encoding="utf-8")
    m.sshd_config.write_text("Include sshd_config.d/*.conf\n", encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {deep} holds Match LocalPort, a block sshd -T -C user= does not evaluate\n")


def test_an_include_it_cannot_follow_is_cannot_tell(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_config.write_text("Include ~/sshd.conf\n", encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {m.sshd_config} includes ~/sshd.conf, which this check does not follow\n")
    m.sshd_config.write_text('Include "/etc/ssh/with space.conf"\n', encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (
        1, f"cannot tell: {m.sshd_config} holds a quoted Include line, which this check does not parse\n")
    m.sshd_config.write_text("Include sshd_config\n", encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, "cannot tell: Include lines nest deeper than 16 levels\n")


@pytest.mark.parametrize("text, why", [
    ('"Match" Address 192.0.2.1\n  PubkeyAuthentication no\n', "holds a quoted Match line"),
    ('AuthorizedKeysFile ".ssh/my keys"\n', "holds a quoted AuthorizedKeysFile line"),
    ("AuthorizedKeysFile '.ssh/my keys'\n", "holds a quoted AuthorizedKeysFile line"),
    ("AuthorizedKeysFile .ssh/my\\ keys\n", "holds AuthorizedKeysFile with a backslash"),
    ("Include sshd_config.d/my\\ file.conf\n", "holds Include with a backslash"),
], ids=["quoted-match-keyword", "authorized-keys-file-in-double-quotes",
        "authorized-keys-file-in-single-quotes", "authorized-keys-file-with-a-backslash",
        "include-with-a-backslash"])
def test_quotes_and_backslashes_sshd_resolves_are_cannot_tell(tmp_path, keys, text, why):
    """sshd takes a keyword without its quotes (misc.c strdelim) and its
    arguments with quotes and backslash escapes resolved (misc.c
    argv_split), and sshd -T prints an AuthorizedKeysFile entry with a
    space as two (servconf.c dump_cfg_strarray_oneline)."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_config.write_text(text, encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {m.sshd_config} {why}, which this check does not parse\n")


def test_a_configuration_file_it_cannot_read_is_cannot_tell(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.sshd_config.unlink()
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: the configuration file {m.sshd_config} cannot be read\n")
    if os.geteuid() != 0:
        m.sshd_config.write_text("Include unreadable.conf\n", encoding="utf-8")
        unreadable = m.sshd_config.parent / "unreadable.conf"
        unreadable.write_text("X11Forwarding no\n", encoding="utf-8")
        unreadable.chmod(0o000)
        rc, out, _ = m.run(USER)
        unreadable.chmod(0o600)
        assert (rc, out) == (1, f"cannot tell: the configuration file {unreadable} cannot be read\n")


# --- how the service starts sshd ------------------------------------------------------

@pytest.mark.parametrize("unit, exec_start", [
    ("ssh.service", "/usr/sbin/sshd -D $SSHD_OPTS"),
    ("ssh.service", "/usr/sbin/sshd -D ${SSHD_OPTS}"),
    ("sshd.service", "/usr/bin/sshd -D"),
], ids=["debian-unit", "braces", "sshd-unit-without-variable"])
def test_a_service_that_starts_sshd_without_options_leaves_the_answer(tmp_path, keys, unit, exec_start):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    m.unit = unit
    m.exec_start = exec_start
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("exec_start, environment, default_ssh, why", [
    ("/usr/sbin/sshd -D -o PubkeyAuthentication=no", "", "SSHD_OPTS=\n",
     "ssh.service starts sshd as /usr/sbin/sshd -D -o PubkeyAuthentication=no, "
     "with options this check does not see"),
    ("/usr/sbin/sshd -D -f /etc/ssh/sshd_config.other $SSHD_OPTS", "", "SSHD_OPTS=\n",
     "ssh.service starts sshd as /usr/sbin/sshd -D -f /etc/ssh/sshd_config.other $SSHD_OPTS, "
     "with options this check does not see"),
    ("/usr/sbin/sshd -D $SSHD_OPTS", "", "SSHD_OPTS='-o PubkeyAuthentication=no'\n",
     "SSHD_OPTS in @DEFAULT@ gives sshd options this check does not see"),
    ("/usr/sbin/sshd -D $SSHD_OPTS", "", "  export SSHD_OPTS=-p2222\n",
     "SSHD_OPTS in @DEFAULT@ gives sshd options this check does not see"),
    ("/usr/sbin/sshd -D $SSHD_OPTS", "LANG=C SSHD_OPTS=-p2222", "SSHD_OPTS=\n",
     "the Environment of ssh.service sets SSHD_OPTS, options for sshd this check does not see"),
    ("/usr/local/bin/wrapper /usr/sbin/sshd -D", "", "SSHD_OPTS=\n",
     "ssh.service starts /usr/local/bin/wrapper, not sshd itself"),
], ids=["option-in-exec-start", "another-configuration-file", "options-in-the-environment-file",
        "exported-in-the-environment-file", "options-in-the-environment", "a-wrapper"])
def test_options_the_service_gives_sshd_are_cannot_tell(tmp_path, keys, exec_start, environment,
                                                         default_ssh, why):
    """sshd applies options from its command line on top of sshd_config,
    and sshd -T does not see the options of the running daemon (sshd(8),
    -f and -o). openssh-server's ssh.service runs sshd -D $SSHD_OPTS with
    EnvironmentFile=-/etc/default/ssh."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.exec_start = exec_start
    m.environment = environment
    m.default_ssh.write_text(default_ssh, encoding="utf-8")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, "cannot tell: " + why.replace("@DEFAULT@", str(m.default_ssh)) + "\n")


def test_without_an_ssh_unit_in_systemd_it_cannot_tell(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.unit = None
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, "cannot tell: systemd has neither ssh.service nor sshd.service loaded, "
                            "so this check cannot see how sshd is started\n")
    # A "no" stays a "no": the service matters only for a yes.
    m.config["pubkeyauthentication"] = "no"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"no: PubkeyAuthentication is no for {USER}\n")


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
    (["allowusers --", "allowusers lsother"], f"no: AllowUsers does not list {USER} or one of its groups"),
    (["denyusers --", f"denyusers {USER}"], f"no: DenyUsers lists {USER} or one of its groups"),
    (["allowgroups --", "allowgroups lsnosuchgroup"],
     f"no: AllowGroups does not list {USER} or one of its groups"),
], ids=["allowed", "allowed-among-others", "not-allowed", "allow-pattern", "allow-user-at-host",
        "denied", "deny-pattern", "denied-and-allow-pattern", "deny-pattern-and-not-allowed",
        "group-allowed", "group-not-allowed", "group-denied", "deny-group-pattern",
        "allow-double-dash-first", "deny-double-dash-first", "allow-group-double-dash-first"])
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


# --- storage that may be gone at the next login ------------------------------------
#
# sshd reads the key file before the session of the login starts. A file
# that is readable only while a session is open, in a home unlocked or
# mounted at login or on a network file system, may be gone for sshd at the
# next login, after password login is off.

@pytest.mark.parametrize("fstype", [
    "ecryptfs", "fuseblk", "nfs", "cifs", "smb2", "autofs", "UNKNOWN (0x1234abcd)",
], ids=["ecryptfs", "fuse", "nfs", "cifs", "smb2", "autofs", "a-type-stat-does-not-know"])
def test_a_key_file_on_a_file_system_that_may_be_gone_at_the_next_login(tmp_path, keys, fstype):
    m = Machine(tmp_path)
    path = os.path.realpath(m.add_key(keys["ed25519"]))
    m.fs_types[os.path.realpath(m.home)] = fstype
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {path} is on a file system of type {fstype}, "
                            "which may not be there or readable at the next login\n")


def test_a_file_system_above_the_home_counts_too(tmp_path, keys):
    """autofs mounts a home on access: the directory above it is of type
    autofs, the home and what is below it of the type it mounts."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    above = os.path.realpath(tmp_path)
    m.fs_types_exact[above] = "autofs"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {above} is on a file system of type autofs, "
                            "which may not be there or readable at the next login\n")


@pytest.mark.parametrize("where", ["home", ".ssh"])
def test_a_mount_point_in_the_home_may_be_mounted_only_while_a_session_is_open(tmp_path, keys, where):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    mounted = os.path.realpath(m.home if where == "home" else path.parent)
    m.mount_dir = mounted
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {mounted} is a mount point in the home of {USER}, "
                            "which may be mounted only while a session is open\n")


@pytest.mark.parametrize("marker", [".ecryptfs", ".home", ".homedir"],
                         ids=["ecryptfs", "systemd-homed-image", "systemd-homed-directory"])
def test_a_home_that_may_be_locked_at_the_next_login(tmp_path, keys, marker):
    """eCryptfs keeps ~/.ecryptfs; systemd-homed keeps a home in
    /home/USER.home or /home/USER.homedir (homectl(1), --image-path)."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    if marker == ".ecryptfs":
        made = Path(os.path.realpath(m.home)) / ".ecryptfs"
        made.mkdir()
    else:
        made = Path(f"{m.home}{marker}")
        made.mkdir()
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {made} is there: the home of {USER} may be encrypted "
                            "and readable only while a session is open\n")


def test_fscrypt_metadata_at_the_root_of_the_file_system(tmp_path, keys):
    """The fscrypt tool keeps its metadata in .fscrypt at the root of the
    file system it encrypts on, and pam_fscrypt unlocks at login."""
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    root = os.path.realpath(tmp_path)
    m.mount_dir = root
    (tmp_path / ".fscrypt").mkdir()
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: {root}/.fscrypt is there: files on that file system may be "
                            "encrypted with fscrypt and readable only while a session is open\n")


def test_a_key_in_another_file_on_storage_that_stays_counts(tmp_path, keys):
    m = Machine(tmp_path)
    m.config["strictmodes"] = "no"
    m.add_key(keys["ed25519"])
    m.fs_types[os.path.realpath(m.home)] = "nfs"
    (m.home / ".ecryptfs").mkdir()
    directory = tmp_path / "keys"
    directory.mkdir()
    (directory / USER).write_text(keys["ed25519"] + "\n", encoding="utf-8")
    m.config["authorizedkeysfile"] = f".ssh/authorized_keys {directory}/%u"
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
], ids=["a-token-it-does-not-know", "wildcard"])
def test_a_key_file_it_cannot_name(tmp_path, keys, entry, source):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["authorizedkeysfile"] = entry
    rc, out, _ = m.run(USER)
    assert (rc, out) == (
        1, f"cannot tell: AuthorizedKeysFile names no file for {USER}, and keys may come from {source}\n")


@pytest.mark.parametrize("keyword, value, source", [
    ("authorizedkeyscommand",
     "/usr/local/bin/keys %u",
     "AuthorizedKeysCommand /usr/local/bin/keys %u, which this check does not run"),
    ("trustedusercakeys",
     "/etc/ssh/user_ca.pub",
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


HIDDEN = ("cannot tell: a key in @FILE@ stands on an earlier line with options as well, "
          "and sshd uses the first line that holds the key\n")


@pytest.mark.parametrize("options", [
    'command="/usr/bin/rrsync /backup",restrict ', "no-pty ", 'from="192.0.2.0/24" ',
    'command="echo \\"a b\\"" ',
], ids=["forced-command", "no-pty", "from", "escaped-quotes"])
def test_the_same_key_on_an_earlier_line_with_options_is_cannot_tell(tmp_path, keys, options):
    """sshd uses the first line that holds the offered key and whose
    options do not refuse the connection, and reads no further
    (auth2-pubkeyfile.c, auth_check_authkeys_file and
    auth_check_authkey_line): a forced command on the first line runs in
    place of a shell, whatever later lines say."""
    m = Machine(tmp_path)
    m.add_key(options + keys["ed25519"])
    path = m.add_key(keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, HIDDEN.replace("@FILE@", str(path)))


def test_the_same_key_with_options_in_an_earlier_file_is_cannot_tell(tmp_path, keys):
    """sshd reads the AuthorizedKeysFile entries in their order
    (auth2-pubkey.c, user_key_allowed)."""
    m = Machine(tmp_path)
    m.add_key('command="/usr/bin/rrsync /backup" ' + keys["ed25519"])
    path = m.add_key(keys["ed25519"], name=".ssh/authorized_keys2")
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, HIDDEN.replace("@FILE@", str(path)))


def test_another_key_without_options_still_counts(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key('command="/usr/bin/rrsync /backup" ' + keys["ed25519"])
    m.add_key(keys["ed25519"])
    path = m.add_key(keys["rsa"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


def test_the_same_key_on_a_later_line_with_options_leaves_the_first(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    m.add_key('command="/usr/bin/rrsync /backup" ' + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("blank", ["\f", "\v", "\r"],
                         ids=["form-feed", "vertical-tab", "carriage-return"])
def test_a_line_that_starts_with_another_blank_than_space_or_tab_holds_no_key(tmp_path, keys, blank):
    """sshd skips only spaces and tabs before a key (misc.c skip_space) and
    then reads the first field as options."""
    m = Machine(tmp_path)
    m.add_key(blank + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))


def test_options_that_end_in_a_comma_make_sshd_refuse_the_line(tmp_path, keys):
    """sshauthopt_parse in auth-options.c fails with "unexpected
    end-of-options" on a comma at the end, and sshd skips the line before it
    compares the key (auth2-pubkeyfile.c, auth_check_authkey_line)."""
    m = Machine(tmp_path)
    m.add_key("no-port-forwarding, " + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))
    # Such a line holds no key for sshd, so it decides nothing about a later
    # line with the same key.
    (tmp_path / "later").mkdir()
    m2 = Machine(tmp_path / "later")
    m2.add_key("restrict, " + keys["ed25519"])
    path = m2.add_key(keys["ed25519"])
    rc, out, _ = m2.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("lines", [
    ["# only a comment", ""], ["ssh-ed25519 AAAAnotakey"], ["not a key at all"],
], ids=["comments", "a-key-that-does-not-parse", "text"])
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


@pytest.mark.parametrize("value", [
    "+ssh-ed25519", "-ssh-rsa", "^ssh-ed25519", "ssh-ed25519,!ssh-ed25519", "ssh-*", "ssh-ed2551?",
], ids=["appended", "removed", "put-first", "negated", "wildcard", "single-character-wildcard"])
def test_accepted_algorithms_that_are_not_a_plain_list_are_cannot_tell(tmp_path, keys, value):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["pubkeyacceptedalgorithms"] = value
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, f"cannot tell: PubkeyAcceptedAlgorithms {value} is not a plain list of names, "
                            "which this check does not expand\n")


def test_an_rsa_key_signs_with_rsa_sha2(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["rsa"])
    m.config["pubkeyacceptedalgorithms"] = "ssh-ed25519,rsa-sha2-512"
    rc, out, _ = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")


@pytest.mark.parametrize("size, counts", [(2048, True), (3072, False)])
def test_an_rsa_key_smaller_than_required_rsa_size_does_not_count(tmp_path, keys, size, counts):
    m = Machine(tmp_path)
    path = m.add_key(keys["rsa"])
    m.config["requiredrsasize"] = str(size)
    rc, out, _ = m.run(USER)
    if counts:
        assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    else:
        assert (rc, out) == (1, _no_key(m, f" (RequiredRSASize {size} refuses an RSA key of 2048 bits)"))


def test_a_certificate_line_does_not_count(tmp_path, keys):
    """sshd matches a plain key the client offers only against a plain key
    line, and a certificate only against a cert-authority line
    (auth2-pubkeyfile.c, auth_check_authkey_line)."""
    m = Machine(tmp_path)
    m.add_key(keys["certificate"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))
    # The certificate's key field under the plain type name does not count either.
    (tmp_path / "plain-name").mkdir()
    m2 = Machine(tmp_path / "plain-name")
    m2.add_key("ssh-ed25519 " + keys["certificate"].split()[1])
    rc, out, _ = m2.run(USER)
    assert (rc, out) == (1, _no_key(m2))


def test_a_type_name_twice_does_not_count(tmp_path, keys):
    """sshd reads the first field as options and refuses the line, while
    ssh-keygen -l skips it (ssh-keygen.c, do_fingerprint)."""
    m = Machine(tmp_path)
    m.add_key("ssh-ed25519 " + keys["ed25519"])
    rc, out, _ = m.run(USER)
    assert (rc, out) == (1, _no_key(m))


@pytest.mark.parametrize("options, counts", [
    ("none", True), ("verify-required", False), ("touch-required", False),
])
def test_a_security_key_counts_only_without_pubkey_auth_options(tmp_path, keys, options, counts):
    m = Machine(tmp_path)
    path = m.add_key(keys["sk"])
    m.config["pubkeyauthoptions"] = options
    rc, out, _ = m.run(USER)
    if counts:
        assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    else:
        assert (rc, out) == (1, _no_key(
            m, " (PubkeyAuthOptions is not none, and this check does not count a security key then)"))


def test_pubkey_auth_options_leave_a_key_that_is_no_security_key(tmp_path, keys):
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    m.config["pubkeyauthoptions"] = "verify-required"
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


def test_a_key_file_the_user_cannot_read_is_a_missing_one(tmp_path, keys):
    """sshd opens the file with the user's ids and takes a file it cannot
    open as no file; the answer says nothing about it either, so that it
    tells nobody whether a path exists. As root, see ssh_key_login.bats."""
    if os.geteuid() == 0:
        pytest.skip("root reads a file without permission")
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    path.chmod(0o000)
    rc, out, _ = m.run(USER)
    path.chmod(0o600)
    assert (rc, out) == (1, _no_key(m))


def test_a_link_to_a_file_the_user_cannot_read_reads_like_a_link_to_nothing(tmp_path, keys):
    if os.geteuid() == 0:
        pytest.skip("root reads a file without permission")
    m = Machine(tmp_path)
    secret = tmp_path / "secret"
    secret.write_text(keys["ed25519"] + "\n", encoding="utf-8")
    secret.chmod(0o000)
    ssh_dir = m.home / ".ssh"
    ssh_dir.mkdir(mode=0o700)
    (ssh_dir / "authorized_keys").symlink_to(secret)
    rc, to_secret, _ = m.run(USER)
    (ssh_dir / "authorized_keys").unlink()
    (ssh_dir / "authorized_keys").symlink_to(tmp_path / "nonexistent")
    rc2, to_nothing, _ = m.run(USER)
    secret.chmod(0o600)
    assert (rc, to_secret) == (rc2, to_nothing) == (1, _no_key(m))


# --- what the check reads, how much and how long ---------------------------------

@pytest.mark.parametrize("strict_modes", ["yes", "no"])
def test_a_fifo_as_key_file_is_not_opened(tmp_path, keys, strict_modes):
    """sshd opens the file with O_NONBLOCK and refuses what is not a regular
    file before it reads (auth2-pubkeyfile.c, auth_openfile), whatever
    StrictModes says. Opening a FIFO for reading blocks until a writer
    comes (fifo(7))."""
    m = Machine(tmp_path)
    m.config["strictmodes"] = strict_modes
    ssh_dir = m.home / ".ssh"
    ssh_dir.mkdir(mode=0o700)
    fifo = ssh_dir / "authorized_keys"
    os.mkfifo(fifo, 0o600)
    rc, out, _ = m.run(USER, timeout=15)
    assert (rc, out) == (1, _no_key(m, f" ({fifo} is not a regular file)"))


def test_a_link_to_a_device_that_never_ends_is_not_read(tmp_path, keys):
    m = Machine(tmp_path)
    m.config["strictmodes"] = "no"
    ssh_dir = m.home / ".ssh"
    ssh_dir.mkdir(mode=0o700)
    (ssh_dir / "authorized_keys").symlink_to("/dev/zero")
    rc, out, _ = m.run(USER, timeout=15)
    assert (rc, out) == (1, _no_key(m, f" ({ssh_dir}/authorized_keys is not a regular file)"))


def _fill(path, key_line, size):
    """Write the key line, then comment lines up to exactly size bytes."""
    text = key_line + "\n"
    while len(text) < size:
        text += "#" * min(199, max(0, size - len(text) - 1)) + "\n"
    path.write_text(text[:size], encoding="utf-8")


@pytest.mark.parametrize("size, answered", [(262144, "yes"), (262145, "cannot tell")])
def test_a_key_file_is_read_up_to_262144_bytes(tmp_path, keys, size, answered):
    m = Machine(tmp_path)
    path = m.add_key("")
    _fill(path, keys["ed25519"], size)
    assert path.stat().st_size == size
    rc, out, _ = m.run(USER)
    if answered == "yes":
        assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    else:
        assert (rc, out) == (1, f"cannot tell: {path} is larger than 262144 bytes, more than this check reads\n")


@pytest.mark.parametrize("lines, answered", [(2000, "yes"), (2001, "cannot tell")])
def test_a_key_file_is_read_up_to_2000_lines(tmp_path, keys, lines, answered):
    m = Machine(tmp_path)
    path = m.add_key("")
    path.write_text(keys["ed25519"] + "\n" + "#\n" * (lines - 1), encoding="utf-8")
    rc, out, _ = m.run(USER)
    if answered == "yes":
        assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    else:
        assert (rc, out) == (1, f"cannot tell: {path} has more than 2000 lines, more than this check reads\n")


def test_reading_the_key_files_stops_at_the_time_limit_and_leaves_nothing_behind(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    pid_file = tmp_path / "ssh-keygen.pid"
    slow = m.bin / "ssh-keygen"
    slow.write_text(f"#!/usr/bin/env bash\necho $$ > '{pid_file}'\nexec sleep 60\n", encoding="utf-8")
    slow.chmod(0o755)
    started = time.monotonic()
    rc, out, _ = m.run(USER, env={"LS_SSH_KEY_FILES_TIME_LIMIT": "2"}, timeout=30)
    assert time.monotonic() - started < 15
    assert (rc, out) == (1, f"cannot tell: reading the key files of {USER} took longer than 2 s\n")
    pid = int(pid_file.read_text(encoding="utf-8"))
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        pytest.fail(f"the stand-in for ssh-keygen (pid {pid}) is still running")


def test_the_reading_side_writes_nothing_to_standard_error(tmp_path, keys):
    """The reading side runs as the user, and harden's standard error is its
    log and the terminal of whoever runs it. A dirname that writes there
    when it runs on the reading side (KL_HOME is set there only) stands in
    for anything the user could make it write."""
    m = Machine(tmp_path)
    path = m.add_key(keys["ed25519"])
    noisy = m.bin / "dirname"
    noisy.write_text("#!/usr/bin/env bash\n"
                     "[ -z \"${KL_HOME:-}\" ] || echo 'written on the reading side' >&2\n"
                     f"exec '{shutil.which('dirname')}' \"$@\"\n", encoding="utf-8")
    noisy.chmod(0o755)
    rc, out, err = m.run(USER)
    assert (rc, out) == (0, f"yes: {USER} can log in over SSH with a key from {path}\n")
    assert "written on the reading side" not in err


# --- control characters do not reach the line ----------------------------------------

def test_control_characters_from_the_configuration_are_not_printed(tmp_path, keys):
    m = Machine(tmp_path)
    m.add_key(keys["ed25519"])
    m.config["authorizedkeysfile"] = ".ssh/keys\x1b]0;title\x07%x"
    rc, out, _ = m.run(USER)
    assert rc == 1
    assert out == (f"cannot tell: AuthorizedKeysFile names no file for {USER}, and keys may come from "
                   "AuthorizedKeysFile .ssh/keys?]0;title?%x, with a token this check does not know\n")


def test_control_characters_from_a_file_name_are_not_printed(tmp_path, keys):
    m = Machine(tmp_path)
    odd = m.home / "keys\x1b]0;title\x07dir"
    odd.mkdir()
    odd.chmod(0o770)
    (odd / "authorized_keys").write_text(keys["ed25519"] + "\n", encoding="utf-8")
    (odd / "authorized_keys").chmod(0o600)
    (m.home / ".ssh").symlink_to(odd)
    rc, out, _ = m.run(USER)
    assert rc == 1
    assert "\x1b" not in out and "\x07" not in out
    assert f"StrictModes refuses it: bad ownership or modes for the directory {m.home}/keys?]0;title?dir" in out


def test_harden_takes_a_user_name_by_the_same_rule_as_the_check():
    """harden names the invoking user in the plan, the SSH findings and a
    command for the admin, and passes it to the check, which refuses a name
    that is not plain: both test it with the same expression."""
    def rule(path):
        lines = path.read_text(encoding="utf-8").splitlines()
        start = lines.index("is_user_name() {")
        return [line.strip() for line in lines[start:start + 4] if "=~" in line]
    check_rule = rule(CHECK)
    assert len(check_rule) == 1
    assert rule(SCRIPTS / "common.sh") == check_rule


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


@pytest.mark.parametrize("name, bits, shown", [
    ("ed25519", "256", "ED25519"), ("rsa", "2048", "RSA"), ("sk", "256", "ED25519-SK"),
])
def test_ssh_keygen_shows_the_size_and_the_type_of_a_key_from_standard_input(keys, name, bits, shown):
    """The script hands ssh-keygen -l -f - only "TYPE KEY" and reads "BITS
    FINGERPRINT COMMENT (TYPE)" back (ssh-keygen.c, fingerprint_one_key)."""
    key_type, blob = keys[name].split()[:2]
    proc = subprocess.run(["ssh-keygen", "-l", "-f", "-"], input=f"{key_type} {blob}\n",
                          capture_output=True, text=True, timeout=60)
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.split()[0] == bits
    assert proc.stdout.rstrip().endswith(f" ({shown})")


def test_ssh_keygen_does_not_show_a_certificate_as_a_plain_key(keys):
    blob = keys["certificate"].split()[1]
    proc = subprocess.run(["ssh-keygen", "-l", "-f", "-"], input=f"ssh-ed25519 {blob}\n",
                          capture_output=True, text=True, timeout=60)
    assert proc.returncode != 0 or not proc.stdout.rstrip().endswith(" (ED25519)")
    proc = subprocess.run(["ssh-keygen", "-l", "-f", "-"], input="ssh-ed25519 AAAAnotakey\n",
                          capture_output=True, text=True, timeout=60)
    assert proc.returncode != 0
