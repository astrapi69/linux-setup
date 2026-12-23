"""Check of a setting's value against its schema (issues #88, #146).

The schemas are in backend/core/settings_schema.py. The reasons are the
messages the settings store raises and the daemon and the CLI pass on.
"""

import re

from .problem import Problem

# mail.recipient is empty or one e-mail address in a conservative form: it
# is written into /etc/linux-setup/security.env, which root shells source
# (etc/cron.daily/chkrootkit.sh), and handed to mail(1) as an argument.
# ASCII letters, digits, ".", "_", "+" and "-" before exactly one "@", the
# first a letter or digit and no empty part between dots; then labels of
# ASCII letters, digits and "-" (not first or last) joined by single dots.
# No whitespace, quote, backslash or other shell metacharacter can pass.
# Limits from RFC 5321 section 4.5.3.1: 64 octets for the local part
# (4.5.3.1.1), 256 for a path (4.5.3.1.3), whose "<" and ">" leave 254 for
# the address. The same rule for the shell: is_mail_address in
# scripts/common.sh.
MAIL_LOCAL_PART_MAX = 64
MAIL_ADDRESS_MAX = 254
_MAIL_LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?"
_MAIL_ADDRESS_RE = re.compile(
    r"[A-Za-z0-9][A-Za-z0-9_+-]*(?:\.[A-Za-z0-9_+-]+)*"
    rf"@{_MAIL_LABEL}(?:\.{_MAIL_LABEL})*"
)
MAIL_ADDRESS_ERROR = "must be empty or one e-mail address"


def is_mail_address(value):
    """True when value is one e-mail address in the form described above."""
    return (
        isinstance(value, str)
        and len(value) <= MAIL_ADDRESS_MAX
        and _MAIL_ADDRESS_RE.fullmatch(value) is not None
        and len(value.split("@", 1)[0]) <= MAIL_LOCAL_PART_MAX
    )


def setting_problems(key, value, schema):
    """[] when schema accepts value for key, else the one problem."""
    if key not in schema:
        return [Problem(key, f"Unknown setting: {key}")]
    rule = schema[key]
    t = rule["type"]
    if t == "bool":
        if not isinstance(value, bool):
            return [Problem(key, f"{key} must be a bool")]
    elif t == "int":
        if isinstance(value, bool) or not isinstance(value, int):
            return [Problem(key, f"{key} must be an int")]
        if "min" in rule and value < rule["min"]:
            return [Problem(key, f"{key} must be >= {rule['min']}")]
        if "max" in rule and value > rule["max"]:
            return [Problem(key, f"{key} must be <= {rule['max']}")]
    elif t == "str":
        if not isinstance(value, str):
            return [Problem(key, f"{key} must be a string")]
        if "choices" in rule and value not in rule["choices"]:
            return [Problem(key, f"{key} must be one of {rule['choices']}")]
        if rule.get("format") == "mail_address" and value != "" and not is_mail_address(value):
            return [Problem(key, f"{key} {MAIL_ADDRESS_ERROR}")]
    elif t == "list":
        if not isinstance(value, list) or not all(isinstance(x, str) for x in value):
            return [Problem(key, f"{key} must be a list of strings")]
    else:
        return [Problem(key, f"Unsupported schema type for {key}: {t}")]
    return []
