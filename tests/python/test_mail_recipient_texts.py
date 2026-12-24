"""What the mail recipient does, as the documentation says it.

The GUI and harden write mail.recipient as CHKROOTKIT_MAIL_TO into
/etc/linux-setup/security.env. The only file that reads it is the cron
script etc/cron.daily/chkrootkit.sh, which is also the only code that sends
mail, and nothing in the repository installs a file into a cron directory:
setting a recipient sends no mail by itself, and the daily check sends none.
The FAQ, the GUI page, the configuration page and SECURITY.md say so. Each
test holds a fact of the code next to the sentences of the documentation it
supports, so that neither changes without the other.
"""

import re
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CRON_SCRIPT = "etc/cron.daily/chkrootkit.sh"
# The other files that name CHKROOTKIT_MAIL_TO: they write it (the daemon's
# apply_system_setting, set_mail_recipient, and harden, which calls it). A
# new file that names the variable fails the first test: decide whether it
# reads it, and check the pages below.
WRITERS = {"backend/linux_setup_backend.py", "scripts/common.sh", "scripts/provision-security.sh"}
# Files that name it and do not read it: the template that
# install-security-timer.sh installs as /etc/linux-setup/security.env, which
# sets it empty, and the comments in install-security-timer.sh and
# install-mailutils.sh that say who reads it.
NAMES_IT = {"security/config/security.env", "scripts/install-security-timer.sh",
            "scripts/install-mailutils.sh"}
# Shell reads the variable by expanding it.
EXPANDS = re.compile(r"\$\{?CHKROOTKIT_MAIL_TO\b")
# A command that sends mail: mail, mailx, sendmail or s-nail with an option,
# with or without its path, or Python's smtplib.
SENDS_MAIL = re.compile(r"(?<![\w./-])(?:/usr/s?bin/)?(?:mail|mailx|sendmail|s-nail)\s+-|\bsmtplib\b")
# A path into a system cron directory (not etc/cron.daily below a checkout,
# as in the Makefile's $(REPO_ROOT)/etc/cron.daily), or the crontab command.
CRON_TARGET = re.compile(r"(?<![\w)}.$-])/etc/cron\.(?:d|daily|hourly|weekly|monthly)\b|(?<![\w/.-])crontab\s")
INSTALL_COMMAND = ("sudo install -m 0755 -o root -g root etc/cron.daily/chkrootkit.sh "
                   "/etc/cron.daily/linux-setup-chkrootkit")

FAQ = "docs/wiki/FAQ-&-Troubleshooting.md"
GUI_PAGE = "docs/wiki/GUI-Dashboard-(Qt).md"
CONFIGURATION = "docs/wiki/Configuration-&-Profiles.md"


def _text(path):
    return (REPO_ROOT / path).read_bytes().decode("utf-8", errors="replace")


def _flat(path):
    """The page with each run of white space as one space, so that a
    sentence is found wherever the Markdown wraps it."""
    return " ".join(_text(path).split())


def _code_files():
    """The tracked files outside the documentation and the tests."""
    out = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "ls-files", "-z"],
        check=True, capture_output=True, text=True, timeout=60,
    ).stdout
    files = [p for p in out.split("\0")
             if p and not p.startswith(("docs/", "tests/")) and not p.endswith(".md")]
    assert CRON_SCRIPT in files
    return files


def test_only_the_cron_script_reads_the_recipient():
    naming = {p for p in _code_files() if "CHKROOTKIT_MAIL_TO" in _text(p)}
    assert naming == WRITERS | NAMES_IT | {CRON_SCRIPT}
    assert {p for p in naming if EXPANDS.search(_text(p))} == {CRON_SCRIPT}
    assert '"${CHKROOTKIT_CONFIG:-/etc/linux-setup/security.env}"' in _text(CRON_SCRIPT)

    faq = _flat(FAQ)
    assert "is written as `CHKROOTKIT_MAIL_TO` into `/etc/linux-setup/security.env`" in faq
    assert "The only file that reads it is the cron script `etc/cron.daily/chkrootkit.sh`" in faq
    assert ("`CHKROOTKIT_MAIL_TO` in `/etc/linux-setup/security.env`, read only by "
            "`etc/cron.daily/chkrootkit.sh`, which linux-setup does not install") in _flat(GUI_PAGE)
    assert ("The mail recipient alone sends no mail: only the cron script "
            "`etc/cron.daily/chkrootkit.sh` reads it") in _flat(CONFIGURATION)


def test_nothing_installs_a_cron_job():
    installs = sorted(p for p in _code_files() if CRON_TARGET.search(_text(p)))
    assert installs == []

    assert "and linux-setup does not install that script" in _flat(FAQ)
    assert "linux-setup does not install it" in _flat("SECURITY.md")
    assert "linux-setup does not install that script" in _flat(CONFIGURATION)


def test_only_the_cron_script_sends_mail():
    senders = sorted(p for p in _code_files() if SENDS_MAIL.search(_text(p)))
    assert senders == [CRON_SCRIPT]
    # Its recipient is the configured one only: it names no address.
    assert "@" not in _text(CRON_SCRIPT)

    faq = _flat(FAQ)
    assert "Setting a mail recipient sends no mail by itself." in faq
    assert ("Apart from that script, nothing in linux-setup sends mail: "
            "the daily check (`security-check.timer`) sends none.") in faq
    assert ("The only code that sends mail, the cron script `etc/cron.daily/chkrootkit.sh`, "
            "mails only to the configured recipient") in _flat("SECURITY.md")


def test_the_cron_script_mails_only_with_a_recipient_and_a_mail_command():
    script = _text(CRON_SCRIPT)
    assert 'MAIL_TO="${CHKROOTKIT_MAIL_TO:-}"' in script
    assert 'if [ -n "$MAIL_TO" ] && command -v mail >/dev/null 2>&1; then' in script
    assert '/usr/sbin/chkrootkit 2>&1 | /usr/bin/mail -s "$MAIL_SUBJECT" "$MAIL_TO"' in script
    assert "/usr/sbin/chkrootkit >/dev/null 2>&1 || true" in script

    faq = _flat(FAQ)
    assert ("When `CHKROOTKIT_MAIL_TO` is set and a `mail` command is found, it pipes the "
            "output to `/usr/bin/mail`; otherwise it discards the output.") in faq
    assert "`mail` at `/usr/bin/mail`" in faq
    assert "chkrootkit at `/usr/sbin/chkrootkit`" in faq


def test_the_documented_install_command_gives_the_script_a_name_cron_runs():
    assert INSTALL_COMMAND in _text(FAQ)
    source, target = INSTALL_COMMAND.split()[-2:]
    assert source == CRON_SCRIPT
    name = Path(target).name
    # run-parts(8) without --lsbsysinit or --regex, as Debian's and Ubuntu's
    # cron and anacron call it for /etc/cron.daily, runs only these names.
    assert re.fullmatch(r"[A-Za-z0-9_-]+", name)
    assert name != "chkrootkit"
    assert "skips a file whose name holds a dot (run-parts(8))" in _flat(FAQ)


def test_make_chkrootkit_runs_the_script_once_from_the_checkout():
    assert "\tsudo bash $(REPO_ROOT)/etc/cron.daily/chkrootkit.sh\n" in _text("Makefile")
    assert "`make chkrootkit` runs the script once from the checkout" in _flat(FAQ)
