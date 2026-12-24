"""Which mail program etc/cron.daily/chkrootkit.sh tests for and calls.

When a recipient is set, the script pipes the chkrootkit output to
/usr/bin/mail. The test before the pipe decides whether there is a mail
program to pipe to. Cron runs the script with the PATH its crontab sets
(Debian's /etc/crontab and /etc/anacrontab each set one), so a test that
looks "mail" up in PATH can find another program than /usr/bin/mail, or
none where /usr/bin/mail is there.

Each case runs the script with /bin/sh on a copy in which /usr/bin/mail
and /usr/sbin/chkrootkit name stand-ins in a temporary directory, with a
PATH that holds only the tools the script calls by name and, where the case
says so, a second mail program.
"""

import os
import shutil
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "etc" / "cron.daily" / "chkrootkit.sh"
MAIL = "/usr/bin/mail"
CHKROOTKIT = "/usr/sbin/chkrootkit"
RECIPIENT = "admin@example.org"
SUBJECT = "chkrootkit report"
OUTPUT = "chkrootkit output\n"


def _program(path, body):
    path.write_text("#!/bin/sh\n" + body, encoding="utf-8")
    path.chmod(0o755)


def _recorder(path, log):
    """A mail program that records its arguments and what it read."""
    cat = shutil.which("cat")
    _program(path, f"printf '%s\\n' \"$@\" > '{log}.args'\n'{cat}' > '{log}.body'\n")


def run_cron_script(tmp_path, *, fixed_mail, mail_in_path, recipient=RECIPIENT):
    """Run the script; fixed_mail: whether the program at /usr/bin/mail is
    there; mail_in_path: whether another mail program is in PATH."""
    fixed = tmp_path / "fixed-mail"
    if fixed_mail:
        _recorder(fixed, tmp_path / "fixed")
    chkrootkit = tmp_path / "chkrootkit"
    _program(chkrootkit, f"printf '{OUTPUT.strip()}\\n'\n")
    path_dir = tmp_path / "path"
    path_dir.mkdir()
    for tool in ("timeout", "hostname"):
        os.symlink(shutil.which(tool), path_dir / tool)
    if mail_in_path:
        _recorder(path_dir / "mail", tmp_path / "path-mail")
    config = tmp_path / "security.env"
    config.write_text(f'CHKROOTKIT_MAIL_TO="{recipient}"\n'
                      f'CHKROOTKIT_MAIL_SUBJECT="{SUBJECT}"\n', encoding="utf-8")

    text = SCRIPT.read_text(encoding="utf-8")
    copy_text = text.replace(MAIL, str(fixed)).replace(CHKROOTKIT, str(chkrootkit))
    # The stand-ins are in place of the real programs, or the run below
    # proves nothing.
    assert MAIL in text and CHKROOTKIT in text
    assert MAIL not in copy_text and CHKROOTKIT not in copy_text
    copy = tmp_path / "chkrootkit.sh"
    copy.write_text(copy_text, encoding="utf-8")
    return subprocess.run(
        ["/bin/sh", str(copy)],
        env={"PATH": str(path_dir), "CHKROOTKIT_CONFIG": str(config)},
        capture_output=True, text=True, timeout=60,
    )


def _mailed(tmp_path, name):
    """(arguments, body) the mail program <name> got, or None if it did not run."""
    args = tmp_path / f"{name}.args"
    if not args.exists():
        return None
    return (args.read_text(encoding="utf-8").splitlines(),
            (tmp_path / f"{name}.body").read_text(encoding="utf-8"))


# PIN: /usr/bin/mail is there and no "mail" is in PATH. The test looks in
# PATH, finds none, and the output is discarded.
def test_mail_at_the_path_the_script_calls_but_none_in_path(tmp_path):
    proc = run_cron_script(tmp_path, fixed_mail=True, mail_in_path=False)
    assert proc.returncode == 0, proc.stderr
    assert _mailed(tmp_path, "fixed") is None


# PIN: /usr/bin/mail is missing and another "mail" is in PATH. The test finds
# that one, the pipe calls the missing /usr/bin/mail: the shell reports it
# as not found, the script ends with 127, and the output is lost.
def test_a_mail_elsewhere_in_path_but_none_at_the_path_the_script_calls(tmp_path):
    proc = run_cron_script(tmp_path, fixed_mail=False, mail_in_path=True)
    assert proc.returncode == 127
    assert "not found" in proc.stderr
    assert _mailed(tmp_path, "path-mail") is None


def test_with_both_the_output_goes_to_the_program_at_the_path_the_script_calls(tmp_path):
    proc = run_cron_script(tmp_path, fixed_mail=True, mail_in_path=True)
    assert proc.returncode == 0, proc.stderr
    assert _mailed(tmp_path, "fixed") == (["-s", SUBJECT, RECIPIENT], OUTPUT)
    assert _mailed(tmp_path, "path-mail") is None


def test_without_a_recipient_nothing_is_mailed(tmp_path):
    proc = run_cron_script(tmp_path, fixed_mail=True, mail_in_path=True, recipient="")
    assert proc.returncode == 0, proc.stderr
    assert _mailed(tmp_path, "fixed") is None
    assert _mailed(tmp_path, "path-mail") is None


def test_without_a_mail_program_nothing_is_mailed(tmp_path):
    proc = run_cron_script(tmp_path, fixed_mail=False, mail_in_path=False)
    assert proc.returncode == 0, proc.stderr
    assert proc.stderr == ""
