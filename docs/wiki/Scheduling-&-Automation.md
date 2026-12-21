# 📅 Scheduling & Automation — Daily Security Checks

`linux-setup` installs systemd timers for recurring security checks. There are currently **three competing timer designs** in the repository (tracked in issue #10):

| Design | Schedule | Unit | Notes |
|--------|----------|------|-------|
| Provision-inline | Daily @ 07:00 | `security-check.service` / `security-check.timer` | Written by `provision-security.sh`; runs `verify-security.sh` |
| `security/systemd/` | Weekly, Sun 03:00 | `security-check.service` / `security-check.timer` | Installed by `install-security.sh`; runs `/usr/local/bin/security_check.sh` |
| `systemd/linux-setup-audit/` | Weekly | `linux-setup-audit.timer` | References `/usr/bin/linux-setup-backend` which is not yet installed |

Manage them:
```bash
sudo systemctl list-timers | grep security-check
sudo systemctl start security-check.service
```

### CI Integration

Use `verify-security-json.sh` for machine-readable reports in pipelines.

➡️ Continue: [🔍 Audit & Reporting](Audit-&-Reporting)