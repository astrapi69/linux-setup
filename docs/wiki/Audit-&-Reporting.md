# 🔍 Audit & Reporting — Analyze Findings

## 🏭 How findings are produced (and what harden installs)

`harden` installs the tools that produce findings (Falco and AIDE in the
desktop and server profiles; USBGuard and OpenSCAP have opt-in
installers), so a fresh system gets the detection stack with one command:

| Installed by harden | Produces findings |
|---------------------|-------------------|
| lynis | `lynis.*` (audit warnings/suggestions; in `audit` only) |
| Falco + local rules | none: no script turns its runtime alerts into findings; verify validates the rules (`falco_rules_validation` in its JSON) and reports a stopped Falco unit (`service.not_running.*`) |
| AIDE + baseline + weekly timer | `aide.*` (integrity changes, missing DB) |
| sysctl baseline (dev-sec) | `sysctl.*` (deviations from the baseline) |
| SSH drop-in (dev-sec) | `ssh.*` (effective config deviations; `ssh.kbd_interactive_with_pam` when keyboard-interactive login with PAM still takes a password, no automatic fix) |
| unattended-upgrades | `updates.*` (disabled automatic updates) |
| AppArmor | `apparmor.*` (disabled / complain mode) |
| verify-processes.sh (built-in) | `proc.*` (suspicious processes/listeners) |
| USBGuard (opt-in installer) | `usbguard.*` (installed but not running) |
| OpenSCAP (opt-in installer) | `openscap.*` (failed compliance rules) |

Checks run in **audit/harden modes** (the scanners, Lynis and chkrootkit,
in **audit** only: a harden run records `scan.not_run_in_harden` instead,
see [What harden skips, and what always runs fresh](Hardening-Guide.md#what-harden-skips-and-what-always-runs-fresh)),
in the **daily timer**
(`security-check.service` → verify-security.sh → the full JSON check
set), and on demand via GUI buttons / CLI subcommands. All findings
share the schema below and flow into `latest.md`, the GUI cards and the
JSON reports automatically.

## Reports

| Report | Path |
|--------|------|
| Human-readable run report | `~/linux-setup-report/latest.md` |
| The same report, one file per run | `/var/log/linux-setup/provision-security_*.md` |
| Provision run JSON | `/var/log/linux-setup/provision-security_*.json` |
| Verification JSON | `~/tmp/linux_setup_security_report.json`; `verify-security.sh` run as root (the daily timer): `/var/lib/linux-setup/reports/security_report.json` |
| Process check JSON | `~/tmp/linux_setup_processes_report.json` |
| AIDE check JSON | `~/tmp/linux_setup_aide_report.json`; run as root (the weekly timer): `/var/lib/linux-setup/reports/aide_report.json` |
| Compliance JSON | `~/tmp/linux_setup_compliance_report.json` |
| Daily timer logs | `/var/log/linux-setup/security_check_*.log` |
| Backend state / report | `/var/lib/linux-setup/state/latest.json`, `/var/lib/linux-setup/reports/latest.md` |

`~` is the home of the user who started the run through sudo or the GUI,
and that user writes the copy there. A run from a root shell without such
a user writes the copy to root's `$HOME`, and only when that directory and
every directory above it belong to root and only root may change them;
otherwise the run records the finding `report.copy_failed` and the report
stays in `/var/log/linux-setup/`.

## View Latest

```bash
xdg-open ~/linux-setup-report/latest.md
```

## JSON Data

All findings share the schema `id`, `title`, `severity`, `status`, `source`.
Sources: `lynis`, `processes`, `ufw`, `sysctl`, `ssh`, `updates`, `apparmor`,
`usbguard`, `aide`, `openscap`, `scan`, `services`, `packages`, `auditd`,
`baseline`.

```bash
jq '.findings[] | {id, title, severity, source}' /var/log/linux-setup/provision-security_*.json
```

The verification report merges the last AIDE and compliance reports
automatically; the process snapshot runs in audit/harden modes and its
findings land in the provision JSON — so `latest.md` and the GUI show
everything without extra steps.

➡️ For incident recovery: [🔄 Rollback & Recovery](Rollback-&-Recovery.md)

---

🧭 **Navigation:** ⬅️ [Previous: Scheduling & Automation](Scheduling-&-Automation.md) · 🏠 [Home](Home.md) · ➡️ [Next: Rollback & Recovery](Rollback-&-Recovery.md)
