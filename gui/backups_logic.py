"""What the backup browser lists and restores (issues #78, #128; decision E5).

Qt-free, so that it is testable without PySide6. The daemon's ListBackups
document names the backups ("backups") and, for each backup of a file that
rollback.sh restores, that file ("targets"), taken from the one list of
those files, BACKED_UP_FILES in scripts/common.sh. The GUI holds no list of
its own: it restores a backup onto the target the document gives, and
restores no backup without one.
"""

BACKUP_DIR = "/var/backups/linux-setup"


def items(listing):
    """The chooser's entries: each backup with its full path."""
    return [f"{BACKUP_DIR}/{name}" for name in listing.get("backups", [])]


def name_of(item):
    """The backup's name, as rollback.sh takes it, of a chooser entry."""
    return item.rsplit("/", 1)[-1]


def target_of(listing, name):
    """The file the backup is restored onto, or None."""
    targets = listing.get("targets")
    if not isinstance(targets, dict):
        return None
    target = targets.get(name)
    return target if isinstance(target, str) and target else None


def no_target_text(listing, name):
    """What the GUI says instead of a restore when target_of is None."""
    if not isinstance(listing.get("targets"), dict):
        return (f"The daemon names no restore target for {name}: it is older than "
                "this GUI. Run harden to install the current one, or restore with "
                "the CLI (see Rollback & Recovery).")
    return (f"{name} is not a backup of a file linux-setup restores, so there is "
            "nothing to restore it onto (see Rollback & Recovery).")
