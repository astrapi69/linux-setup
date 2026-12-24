"""Names a caller passes: a profile and a backup (issues #128, #146).

A profile and a backup are names, never paths. The daemon, the CLI and
the services check them before anything runs or is read.
"""

import re

# A profile is a name, never a path: 1 to 64 ASCII letters, digits, "_" and
# "-", the first a letter or digit. provision-security.sh reads
# security/profiles/<name>.conf of its own tree and refuses a name without
# that file. The same rule for the scripts: is_profile_name in
# scripts/common.sh.
PROFILE_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}")
PROFILE_NAME_ERROR = "not a profile name; a profile is the name of a file in security/profiles"


def check_profile_name(profile):
    """Return profile when it is a profile name; raise ValueError otherwise.

    The message does not repeat the value.
    """
    if not isinstance(profile, str) or PROFILE_NAME_RE.fullmatch(profile) is None:
        raise ValueError(PROFILE_NAME_ERROR)
    return profile


def is_backup_name(name):
    """A backup is named as rollback.sh --list prints it.

    The name of a file directly in the backup directory: not empty, no "/",
    not "." or "..", not starting with "-". rollback.sh --restore takes the
    same names.
    """
    return (isinstance(name, str) and name not in ("", ".", "..")
            and "/" not in name and "\0" not in name and not name.startswith("-"))
