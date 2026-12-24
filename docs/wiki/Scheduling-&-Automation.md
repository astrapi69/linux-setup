# 📅 Scheduling & Automation — Daily Security Checks

`linux-setup` uses **one canonical timer design** (consolidated in issue #69):

| Unit | Schedule | Executes |
|------|----------|----------|
| `security-check.timer` / `security-check.service` | Daily @ 07:00 (+ up to 10m randomized delay) | `/usr/local/lib/linux-setup/scripts/verify-security.sh` (root-owned install, issue #63) |
| `aide-check.timer` / `aide-check.service` | Weekly, Sun 04:00 (+ up to 30m delay, idle IO) | `/usr/local/lib/linux-setup/scripts/check-aide.sh` (installed by `install-aide.sh`) |

The `security-check` unit files live in `security/systemd/` (single source of truth) and are
installed identically by `provision-security.sh harden` (also run by
`make install-stack` and the TUI's install entry) and by
`install-security-timer.sh`. The executed scripts are copied to
`/usr/local/lib/linux-setup/scripts/` (root:root) so the timer never runs
code from a user-writable checkout.

**Upgrading from an earlier layout:** an early layout of linux-setup
installed a weekly audit timer and service and two launchers in `/usr/bin`
that ran code from `/opt/linux-setup`. `harden` stops and disables those
units, backs up the units and launchers to `/var/backups/linux-setup` and
removes them; until then `audit` reports them (`setup.earlier_units_present`).
`/opt/linux-setup` itself is only reported (`setup.earlier_tree_present`):
nothing starts from it once the units are gone, so review it and remove it
yourself.

Manage it:
```bash
sudo systemctl list-timers | grep security-check
sudo systemctl start security-check.service
```

> **Note:** the service exits 0 even when the audit finds problems —
> findings belong in the report, not in the service exit code
> (issue #133). A "failed" unit means the audit itself broke, not that
> it found something. `verify-security-json.sh` keeps 1-on-findings
> semantics for CI pipelines.

### CI Integration

Use `verify-security-json.sh` for machine-readable reports in pipelines.

---

🧭 **Navigation:** ⬅️ [Previous: Configuration & Profiles](Configuration-&-Profiles.md) · 🏠 [Home](Home.md) · ➡️ [Next: Audit & Reporting](Audit-&-Reporting.md)
