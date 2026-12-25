"""Names a caller passes: a profile, a compliance profile and a backup
(issues #128, #146).

A profile and a backup are names, never paths. The daemon, the CLI and
the services check them before anything runs or is read. A backup's name
also says which file it was taken of (is_backup_of).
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


# A compliance profile is an XCCDF profile of the datastream, named as
# compliance-scan.sh's resolve_profile takes it: the full id, the part of
# one after xccdf_org.ssgproject.content_profile_, or "cis". A full id is an
# xsd:NCName (XCCDF 1.2.1 schema, profileIdType), and the part after the
# prefix consists of the characters an NCName may hold after its first. So
# each is one or more NameChar of XML 1.0 (Fifth Edition) production [4a]
# without ":" (Namespaces in XML 1.0, Third Edition, production [4] NCName).
# The script refuses an id its datastream does not list.
_NCNAME_CHARS = (
    "A-Za-z0-9_.\\-"
    "\u00b7\u00c0-\u00d6\u00d8-\u00f6\u00f8-\u037d\u037f-\u1fff\u200c-\u200d"
    "\u203f-\u2040\u2070-\u218f\u2c00-\u2fef\u3001-\ud7ff\uf900-\ufdcf"
    "\ufdf0-\ufffd\U00010000-\U000effff"
)
COMPLIANCE_PROFILE_RE = re.compile("[" + _NCNAME_CHARS + "]+")
COMPLIANCE_PROFILE_ERROR = ("not a compliance profile; a compliance profile is the id "
                            "of an XCCDF profile of the datastream or its short name")


def check_compliance_profile(profile):
    """Return profile when it has the form of a compliance profile; raise
    ValueError otherwise.

    The message does not repeat the value.
    """
    if not isinstance(profile, str) or COMPLIANCE_PROFILE_RE.fullmatch(profile) is None:
        raise ValueError(COMPLIANCE_PROFILE_ERROR)
    return profile


def is_backup_name(name):
    """A backup is named as rollback.sh --list prints it.

    The name of a file directly in the backup directory: not empty, no "/",
    not "." or "..", not starting with "-". rollback.sh --restore takes the
    same names.
    """
    return (isinstance(name, str) and name not in ("", ".", "..")
            and "/" not in name and "\0" not in name and not name.startswith("-"))


# What follows a file's name and "_" in the name of one of its backups:
# the stamp YYYY-MM-DD_HHMMSS and, for the second and later backup of one
# second, "." and a number from 1 without a leading zero (backup_config in
# scripts/common.sh). The digits are written [0-9]: \d also takes the
# digits of other scripts.
BACKUP_STAMP_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}(?:\.[1-9][0-9]*)?")


def is_backup_of(name, path):
    """True when name is a name backup_config gives a backup of the file at path.

    The file's name, "_" and the stamp; rollback.sh restores a backup only
    onto the file this binds it to. The same rule for the scripts:
    is_backup_of in scripts/common.sh.
    """
    if not isinstance(name, str) or not isinstance(path, str):
        return False
    file_name = path.rsplit("/", 1)[-1]
    prefix = f"{file_name}_"
    return (file_name != "" and name.startswith(prefix)
            and BACKUP_STAMP_RE.fullmatch(name[len(prefix):]) is not None)


def backup_targets(backups, files):
    """{backup name: file} for each backup that is one of a file in files
    (is_backup_of), the file a restore puts it back onto. A backup of no
    file in files has no entry. files is BACKED_UP_FILES, where no two
    files share a file name, so a backup is one of at most one of them."""
    targets = {}
    for name in backups:
        for path in files:
            if is_backup_of(name, path):
                targets[name] = path
                break
    return targets
