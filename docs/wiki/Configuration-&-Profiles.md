# ⚙️ Configuration & Profiles — Customize Hardening

## Configuration

- `/etc/default/linux-setup` — global vars (`LS_REPO`, `LOG_DIR`, `LS_PROFILE`), written by the provisioner

## Profiles

Profiles are defined in `security/profiles/<name>.conf` and applied by
`provision-security.sh --profile <name>` (default: `desktop`):

| Profile | Falco | AIDE | UFW outgoing |
|---------|-------|------|--------------|
| `desktop` (default) | ✅ | ✅ | allow (usability-first) |
| `server` | ✅ | ✅ | **deny** + allowlist (DNS, HTTP/HTTPS, NTP) |
| `minimal` | ❌ | ❌ | allow |

All profiles keep the core hardening: UFW, fail2ban, auditd, sysctl and
SSH baselines, automatic updates, and the audit tooling.

A profile is given by its name only, never as a path: 1 to 64 ASCII
letters, digits, `_` and `-`, starting with a letter or digit. Any other
value and unknown profile names are rejected. The selected profile is recorded in
the JSON report and in `/etc/default/linux-setup` (`LS_PROFILE`), where the daily
check reads it; `install-security-timer.sh` (`make install-timer`) keeps it when it
writes that file again.

## Settings

The GUI has a **Settings** dialog (issue #88) with two tabs:

- **General** (user-level, no root): default profile, refresh interval,
  auto-open report, notifications, preview-before-read-only-actions.
  Stored in `~/.config/linux-setup/settings.json`.
- **System** (root-level, via the D-Bus daemon): automatic updates, timer
  schedule, mail recipient, process allowlist, expected listeners.
  Stored in `/etc/linux-setup/settings.json`. Changes show **old → new**
  and require explicit confirmation, then polkit authentication.
  The mail recipient alone sends no mail: only the cron script
  `etc/cron.daily/chkrootkit.sh` reads it, and linux-setup does not install
  that script ([I set a mail recipient and get no mail](FAQ-&-Troubleshooting.md#i-set-a-mail-recipient-and-get-no-mail)).

Root-change consent (preview + confirm + polkit) is **not disableable**.

CLI: `linux-setup config list|get|set` manages the user-level store.
Full field reference with effects: [GUI Dashboard — Settings](GUI-Dashboard-(Qt).md#️-settings-dialog--field-reference).

## Backups

Before harden, the SSH fix, the firewall fix, `install-aide.sh`,
`install-auditd.sh`, `install-falco.sh` or a change of a System setting
changes one of the config files listed in
[🔄 Rollback & Recovery](Rollback-&-Recovery.md), the previous file is copied to
`/var/backups/linux-setup/`.

---

🧭 **Navigation:** ⬅️ [Previous: CLI & Script Reference](CLI-&-Script-Reference.md) · 🏠 [Home](Home.md) · ➡️ [Next: Scheduling & Automation](Scheduling-&-Automation.md)
