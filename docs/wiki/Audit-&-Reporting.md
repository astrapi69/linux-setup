# 🔍 Audit & Reporting — Analyze Findings

Reports are generated in:
- `/var/log/linux-setup/security_check_*.log`
- `~/linux-setup-report/latest.md`

## View Latest
```bash
xdg-open ~/linux-setup-report/latest.md
```

JSON Data
---------

Parse programmatically:

```bash
jq '.findings[] | {id, title, severity}' /var/log/linux-setup/provision-security_*.json
```

➡️ For incident recovery: [🔄 Rollback & Recovery](Rollback-&-Recovery)