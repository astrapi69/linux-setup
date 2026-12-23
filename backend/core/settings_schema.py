"""The settings and their defaults (issues #88, #146).

User-level settings: ~/.config/linux-setup/settings.json (no root needed).
System-level settings: /etc/linux-setup/settings.json, changed via the
D-Bus daemon with polkit and consent (#62, #86), never directly by the GUI.

Root-change consent is deliberately NOT a setting: preview, explicit
consent and polkit always apply to root changes (#86).

Schema: key -> {"type": ..., optional "choices", "min", "max", "format"}.
backend/validation/settings.py checks a value against it; the format
"mail_address" is its is_mail_address.
"""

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
