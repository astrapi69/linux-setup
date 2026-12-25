"""Settings store (issues #88, #146).

The settings, their schemas and defaults are the model in
backend/core/settings_schema.py; a value is checked by
backend/validation/settings.py, which also holds the mail address rule
(is_mail_address, MAIL_ADDRESS_ERROR). This module keeps both names of
that rule. The store keeps the values in a file.
"""

import json
from pathlib import Path

from ..core.settings_schema import (
    SYSTEM_DEFAULTS, SYSTEM_SCHEMA, USER_DEFAULTS, USER_SCHEMA,
)
from ..validation.settings import MAIL_ADDRESS_ERROR, is_mail_address, setting_problems
from .files import write_whole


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
        """Put the values in the file whole and on disk (files.write_whole):
        the new file is synced, renamed over the previous one and its
        directory synced, so a power loss after save returns keeps them,
        and the name is given only to a file whose data were synced first.
        Where the directory cannot be synced (no os.O_DIRECTORY, or a file
        system whose fsync of a directory fails with EINVAL or EBADF), save
        returns without it. A save that fails, the error raised, keeps the
        previous file and leaves nothing beside it; any other failed sync
        of the directory is raised with the new file in place.
        """
        self.path.parent.mkdir(parents=True, exist_ok=True)
        write_whole(self.path, json.dumps(self._values, ensure_ascii=False, indent=2))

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
