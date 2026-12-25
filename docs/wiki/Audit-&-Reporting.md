# 🔍 Audit & Reporting — Analyze Findings

## 🏭 How findings are produced (and what harden installs)

`harden` installs the tools that produce findings (Falco and AIDE in the
desktop and server profiles; USBGuard and OpenSCAP have opt-in
installers), so a fresh system gets the detection stack with one command:

| Installed by harden | Produces findings |
|---------------------|-------------------|
| lynis | `lynis.*` (audit warnings/suggestions; in `audit` only) |
| Falco + local rules | `falco.alerts`: its alerts of priority warning and above since the run before, as one finding (see [Falco alerts](#falco-alerts)); verify also validates the rules (`falco_rules_validation` in its JSON) and reports a stopped Falco unit (`service.not_running.*`) |
| AIDE + baseline + weekly timer | `aide.*` (integrity changes, missing DB) |
| sysctl baseline (dev-sec) | `sysctl.*` (deviations from the baseline) |
| SSH drop-in (dev-sec) | `ssh.*` (effective config deviations; `ssh.kbd_interactive_with_pam` when keyboard-interactive login with PAM still takes a password, no automatic fix; `ssh.config_unreadable` when sshd prints its configuration neither with `sshd -T` nor with `sshd -G`, so the SSH baseline was not checked, no automatic fix) |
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
`baseline`, `falco`, `settings`.

```bash
jq '.findings[] | {id, title, severity, source}' /var/log/linux-setup/provision-security_*.json
```

The verification report merges the last AIDE and compliance reports
automatically; the process snapshot runs in audit/harden modes and its
findings land in the provision JSON — so `latest.md` and the GUI show
everything without extra steps.

## Falco alerts

When the profile expects Falco (`ENABLE_FALCO` in its file) and a Falco unit
runs, the verification reads the alerts Falco wrote to the journal of that
unit and reports them as one finding, `falco.alerts`, source `falco`. The
daily timer and the audit and harden runs get it through the verification.
For example:

```
Falco raised 3 alerts since 2026-12-23 06:50:00 UTC, the highest of priority Critical
```

- **Where the alerts come from:** the units of the Falco package discard its
  standard output; an alert reaches the journal through Falco's syslog output,
  which `falco.yaml` turns on, with the rule's priority as its syslog
  priority (Falco 0.45.2). The check reads them with
  `journalctl --priority=warning`.
- **Which alerts count:** priority warning and above (emergency, alert,
  critical, error, warning). Alerts of priority notice, informational and
  debug, and Falco's own log messages, do not count.
- **The period:** the time since the timer's run before: 24 hours, or 7 days
  with the weekly schedule (`timer.schedule`), plus the 10 minutes the timer
  may start late (`RandomizedDelaySec=10m`), so that two runs leave no gap. A
  run started by hand looks back as far. The check reads at most the newest
  10000 journal entries of that period; when it reaches that limit, the
  title says "at least".
- **Severity:** high when one of the alerts has priority critical or above,
  otherwise medium. There is no fix for the finding; it goes away when no
  alert of priority warning or above falls in the period.
- **What the finding holds:** the count, the highest priority and the start
  of the period in the title; in the detail the three rules that fired most,
  with their counts; as its solution the `journalctl` command that lists the
  alerts. Falco names the rule only in its JSON output (`json_output: true`);
  with its default text output the detail says that the alerts do not name
  the rule. The text of an alert (the command lines, file and user names it
  reports) does not go into the finding; a rule name is cut to 64 characters
  of letters, digits, spaces and `_-./:`.
- **No finding:** when the profile does not expect Falco, no Falco unit runs
  (a missing package or a stopped unit is reported by the package and service
  checks), or the journal cannot be read (the run prints a warning). Run as
  another user than root, the journal may hide Falco's messages; the run says
  so.

➡️ For incident recovery: [🔄 Rollback & Recovery](Rollback-&-Recovery.md)

---

🧭 **Navigation:** ⬅️ [Previous: Scheduling & Automation](Scheduling-&-Automation.md) · 🏠 [Home](Home.md) · ➡️ [Next: Rollback & Recovery](Rollback-&-Recovery.md)
