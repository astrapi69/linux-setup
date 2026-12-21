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
from pathlib import Path

# Schema: key -> {"type": ..., optional "choices", "min", "max"}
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
    "mail.recipient": {"type": "str"},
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
