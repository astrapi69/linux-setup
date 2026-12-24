"""Qt-free text for the Backups dialog when there is no backup yet.

harden copies a file to /var/backups/linux-setup/ before it changes it, and
so do the fixes whose catalog entry has "backup": True
(backend/core/fixes.py) and the installers that call a backup function of
scripts/common.sh. The fixes come from the catalog, so a fix that starts to
back up is named without an edit here; the installers are listed below,
and tests/python/test_backup_texts.py binds the list to the scripts.
"""

from backend.core.fixes import FIXES

BACKUP_DIR = "/var/backups/linux-setup/"

# The scripts/install-*.sh that call a backup function of scripts/common.sh.
INSTALLERS = (
    "install-aide.sh",
    "install-auditd.sh",
    "install-falco.sh",
    "install-firewall.sh",
    "install-ufw.sh",
)


def fixes_with_backup():
    """The fix ids whose catalog entry backs up, in catalog order."""
    return [fix_id for fix_id, entry in FIXES.items() if entry.get("backup")]


def empty_backups_text():
    """What the Backups dialog says when the backup list is empty."""
    lines = [
        "No config backups yet.",
        "",
        f"These copy a file to {BACKUP_DIR} before they change it:",
        "- harden (the files listed on the wiki page Rollback & Recovery)",
    ]
    lines += [f"- the fix {fix_id}" for fix_id in fixes_with_backup()]
    lines += [f"- {name}" for name in INSTALLERS]
    return "\n".join(lines)
