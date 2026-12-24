"""security/config/security.env sets only keys that something reads.

install-security-timer.sh installs the template as
/etc/linux-setup/security.env. A key that no program reads promises a
setting that does nothing, such as an address for e-mail reports that
nothing sends. The readers are the repository's shell scripts and Python
code outside tests/: a shell script reads KEY as $KEY or ${KEY...}, Python
as the string "KEY" or 'KEY'.
"""

import re
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
TEMPLATE = "security/config/security.env"


def template_keys():
    text = (REPO_ROOT / TEMPLATE).read_text(encoding="utf-8")
    return re.findall(r"^[ \t]*([A-Za-z_][A-Za-z0-9_]*)=", text, re.M)


def reader_texts():
    result = subprocess.run(
        ["git", "ls-files", "-z", "--", "*.sh", "*.py"],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    names = [n for n in result.stdout.split("\0") if n and not n.startswith("tests/")]
    # The search below passes on an empty list without looking at anything.
    assert "etc/cron.daily/chkrootkit.sh" in names
    return [(REPO_ROOT / n).read_text(encoding="utf-8") for n in names]


def is_read(key, text):
    return bool(re.search(r"\$\{?" + key + r"\b", text)
                or re.search(r"[\"']" + key + r"[\"']", text))


def test_the_reader_pattern_tells_a_read_from_a_mention():
    assert is_read("CHKROOTKIT_MAIL_TO", 'MAIL_TO="${CHKROOTKIT_MAIL_TO:-}"')
    assert is_read("EMAIL", 'mail -s report "$EMAIL"')
    assert is_read("EMAIL", 'os.environ.get("EMAIL")')
    assert not is_read("EMAIL", "# configure EMAIL in security.env")
    assert not is_read("EMAIL", "EMAIL_TO=$x")


def test_every_key_the_template_sets_is_read_by_a_script():
    texts = reader_texts()
    unread = [key for key in template_keys() if not any(is_read(key, t) for t in texts)]
    assert unread == []
