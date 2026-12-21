# 🔍 Audit & Reporting — Analyze Findings

## Reports

| Report | Path |
|--------|------|
| Human-readable run report | `~/linux-setup-report/latest.md` |
| Provision run JSON | `/var/log/linux-setup/provision-security_*.json` |
| Verification JSON | `~/tmp/linux_setup_security_report.json` |
| Process check JSON | `~/tmp/linux_setup_processes_report.json` |
| AIDE check JSON | `~/tmp/linux_setup_aide_report.json` |
| Compliance JSON | `~/tmp/linux_setup_compliance_report.json` |
| Daily timer logs | `/var/log/linux-setup/security_check_*.log` |
| Backend state / report | `/var/lib/linux-setup/state/latest.json`, `/var/lib/linux-setup/reports/latest.md` |

## View Latest

```bash
xdg-open ~/linux-setup-report/latest.md
```

## JSON Data

All findings share the schema `id`, `title`, `severity`, `status`, `source`.
Sources: `lynis`, `processes`, `ufw`, `sysctl`, `ssh`, `updates`, `apparmor`,
`usbguard`, `aide`, `openscap`.

```bash
jq '.findings[] | {id, title, severity, source}' /var/log/linux-setup/provision-security_*.json
```

The verification report merges the last AIDE and compliance reports
automatically; the process snapshot runs in audit/harden modes and its
findings land in the provision JSON — so `latest.md` and the GUI show
everything without extra steps.

➡️ For incident recovery: [🔄 Rollback & Recovery](Rollback-&-Recovery.md)
