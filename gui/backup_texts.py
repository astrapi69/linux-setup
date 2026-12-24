"""Qt-free text for the Backups dialog when there is no backup yet.

harden copies a file to /var/backups/linux-setup/ before it changes it, and
so do the fixes whose catalog entry has "backup": True
(backend/core/fixes.py), the installers that call a backup function of
scripts/common.sh and the daemon before a System setting rewrites a file
(backend/services.py, setting_file). The fixes come from the catalog, so a
fix that starts to back up is named without an edit here; the installers
and the System settings are listed below, since this module may not import
backend.services, and tests/python/test_backup_texts.py binds the lists to
the scripts, to setting_file and to the labels of the settings dialog.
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

# The System settings whose change rewrites a file, with their label on the
# System tab of the settings dialog, in the order of SYSTEM_SCHEMA.
SYSTEM_SETTINGS = (
    ("updates.auto", "Automatic security updates"),
    ("timer.schedule", "Timer schedule"),
    ("mail.recipient", "Mail recipient"),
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
    lines += [f"- the System setting {label}" for _, label in SYSTEM_SETTINGS]
    return "\n".join(lines)
