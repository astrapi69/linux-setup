#!/usr/bin/env python3
"""Settings store (issue #88).

The settings, their schemas and defaults are the model in
backend/core/settings_schema.py; a value is checked by
backend/validation/settings.py, which also holds the mail address rule
(is_mail_address, MAIL_ADDRESS_ERROR) the backend uses where it writes the
recipient. The store keeps the values in a file.
"""

import json
import os
from pathlib import Path

from .core.settings_schema import (
    SYSTEM_DEFAULTS, SYSTEM_SCHEMA, USER_DEFAULTS, USER_SCHEMA,
)
from .validation.settings import MAIL_ADDRESS_ERROR, is_mail_address, setting_problems


def _validate(key, value, schema):
    if key not in schema:
        raise KeyError(f"Unknown setting: {key}")
    problems = setting_problems(key, value, schema)
    if problems:
        raise ValueError(problems[0].reason)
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
