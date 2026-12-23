#!/usr/bin/env python3
"""Settings store with schema validation (issue #88).

User-level settings: ~/.config/linux-setup/settings.json (no root needed).
System-level settings: /etc/linux-setup/settings.json — changed via the
D-Bus daemon with polkit + consent (#62, #86), never directly by the GUI.

Root-change consent is deliberately NOT a setting: preview + explicit
consent + polkit always apply to root changes (#86).
"""

import json
import os
import re
from pathlib import Path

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


# Schema: key -> {"type": ..., optional "choices", "min", "max", "format"}
USER_SCHEMA = {
    "consent.preview_readonly": {"type": "bool"},
    "report.auto_open": {"type": "bool"},
    "gui.refresh_interval_sec": {"type": "int", "min": 5, "max": 3600},
    "profile.default": {"type": "str", "choices": ["desktop", "server", "minimal"]},
    "notifications.enabled": {"type": "bool"},
}

SYSTEM_SCHEMA = {
    "updates.auto": {"type": "bool"},
    "timer.schedule": {"type": "str", "choices": ["daily-07:00", "weekly-sun-03:00"]},
    "mail.recipient": {"type": "str", "format": "mail_address"},
    "process.allowlist": {"type": "list"},
    "listeners.expected": {"type": "list"},
}

USER_DEFAULTS = {
    "consent.preview_readonly": True,
    "report.auto_open": False,
    "gui.refresh_interval_sec": 60,
    "profile.default": "desktop",
    "notifications.enabled": True,
}

SYSTEM_DEFAULTS = {
    "updates.auto": True,
    "timer.schedule": "daily-07:00",
    "mail.recipient": "",
    "process.allowlist": [],
    "listeners.expected": [],
}


def _validate(key, value, schema):
    if key not in schema:
        raise KeyError(f"Unknown setting: {key}")
    rule = schema[key]
    t = rule["type"]
    if t == "bool":
        if not isinstance(value, bool):
            raise ValueError(f"{key} must be a bool")
    elif t == "int":
        if isinstance(value, bool) or not isinstance(value, int):
            raise ValueError(f"{key} must be an int")
        if "min" in rule and value < rule["min"]:
            raise ValueError(f"{key} must be >= {rule['min']}")
        if "max" in rule and value > rule["max"]:
            raise ValueError(f"{key} must be <= {rule['max']}")
    elif t == "str":
        if not isinstance(value, str):
            raise ValueError(f"{key} must be a string")
        if "choices" in rule and value not in rule["choices"]:
            raise ValueError(f"{key} must be one of {rule['choices']}")
        if rule.get("format") == "mail_address" and value != "" and not is_mail_address(value):
            raise ValueError(f"{key} {MAIL_ADDRESS_ERROR}")
    elif t == "list":
        if not isinstance(value, list) or not all(isinstance(x, str) for x in value):
            raise ValueError(f"{key} must be a list of strings")
    else:
        raise ValueError(f"Unsupported schema type for {key}: {t}")
    return value


class SettingsStore:
    def __init__(self, path, schema, defaults=None):
        self.path = Path(path)
        self.schema = schema
        if defaults is None:
            if schema is USER_SCHEMA:
                defaults = USER_DEFAULTS
            elif schema is SYSTEM_SCHEMA:
                defaults = SYSTEM_DEFAULTS
            else:
                defaults = {}
        self.defaults = dict(defaults)
        self._values = dict(self.defaults)
        self.load()

    def load(self):
        """Merge stored values over defaults; corrupt files fall back."""
        self._values = dict(self.defaults)
        try:
            with open(self.path, encoding="utf-8") as f:
                stored = json.load(f)
            if isinstance(stored, dict):
                for key, value in stored.items():
                    if key in self.schema:
                        try:
                            self._values[key] = _validate(key, value, self.schema)
                        except ValueError:
                            pass  # ignore invalid stored values, keep default
        except (OSError, json.JSONDecodeError):
            pass
        return dict(self._values)

    def get(self, key):
        if key not in self.schema:
            raise KeyError(f"Unknown setting: {key}")
        return self._values[key]

    def set(self, key, value):
        self._values[key] = _validate(key, value, self.schema)

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(self._values, f, ensure_ascii=False, indent=2)
        os.replace(tmp, self.path)

    def as_dict(self):
        return dict(self._values)


def user_store():
    return SettingsStore(
        Path.home() / ".config" / "linux-setup" / "settings.json",
        USER_SCHEMA, USER_DEFAULTS,
    )


def system_store():
    return SettingsStore(
        Path("/etc/linux-setup/settings.json"),
        SYSTEM_SCHEMA, SYSTEM_DEFAULTS,
    )
