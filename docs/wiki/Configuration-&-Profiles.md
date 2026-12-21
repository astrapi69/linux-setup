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

Unknown profile names are rejected. The selected profile is recorded in
the JSON report and in `/etc/default/linux-setup` (`LS_PROFILE`).

## Backups

Before any config change the previous file is copied to
`/var/backups/linux-setup/` — see [🔄 Rollback & Recovery](Rollback-&-Recovery).

➡️ Next: [📅 Scheduling & Automation](Scheduling-&-Automation)
