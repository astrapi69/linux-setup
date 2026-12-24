"""Qt-free settings helpers for the GUI dialog (issue #88).

Testable without PySide6; the dialog imports these for the consent
summary (old -> new) and allowlist editing.
"""


SYSTEM_LOADING = ("Loading the system settings from the daemon "
                  "(authentication may be required)...")

# Placeholder of the Mail recipient field: the setting is read only by the
# cron script, which linux-setup does not install (FAQ, "I set a mail
# recipient and get no mail").
MAIL_RECIPIENT_HINT = "No mail unless you install etc/cron.daily/chkrootkit.sh by hand"


def system_load_failed(error):
    """Text for the System tab when the daemon did not return the settings.

    No values are shown in their place, and the tab saves nothing: without
    the current values there is no old -> new to confirm.
    """
    return (f"The system settings could not be loaded: {error}\n"
            "No values are shown and nothing on this tab is saved. "
            "Open Settings again to retry.")


def changed_keys(old, new):
    """Return [(key, old_value, new_value)] for differing entries.

    old is None while the current values are not known (not loaded yet, or
    loading failed): then nothing can be shown as old -> new, and no
    change is returned.
    """
    if old is None:
        return []
    changes = []
    for key in sorted(new):
        if key not in old or old[key] != new[key]:
            changes.append((key, old.get(key), new[key]))
    return changes


def parse_allowlist(text):
    """One entry per line; '#' comments and blank lines ignored."""
    entries = []
    for line in text.splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            entries.append(line)
    return entries


def format_allowlist(entries):
    return "\n".join(entries) + ("\n" if entries else "")
