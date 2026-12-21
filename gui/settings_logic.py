"""Qt-free settings helpers for the GUI dialog (issue #88).

Testable without PySide6; the dialog imports these for the consent
summary (old -> new) and allowlist editing.
"""


def changed_keys(old, new):
    """Return [(key, old_value, new_value)] for differing entries."""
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
