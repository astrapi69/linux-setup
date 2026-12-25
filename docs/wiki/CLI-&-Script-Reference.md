# 🧰 CLI & Script Reference — Command Overview

## Unified CLI (`linux-setup`, Poetry entry point)

| Subcommand | Function |
|------------|----------|
| `audit [--profile P] [--quick]` | Read-only checks + Lynis + chkrootkit (left out with `--quick`) + process snapshot + report |
| `plan [--profile P] [--json]` | Read-only preview of what harden would do (no root) |
| `harden [--profile P] [--yes]` | Provision the baseline; interactive consent unless `--yes`, without a terminal only with `--yes` |
| `fix <id> [--yes]` | Targeted fix (e.g. `ssh.password_auth_enabled`, `firewall.disabled`) |
| `processes [--json]` | Process snapshot check (suspicious executables, listeners, …) |
| `aide [--json]` | AIDE integrity check against the baseline (`check-aide.sh`), as root |
| `compliance [--profile ID] [--json]` | OpenSCAP CIS/STIG scan (opt-in) |
| `rollback list` / `rollback restore BACKUP TARGET` | Config backups |
| `config list/get/set` | User-level settings |
| `latest` | Last run state (JSON) |

`audit`, `harden`, `fix`, `aide` and `rollback` run the scripts directly,
not through the D-Bus daemon, and need root.

With `--json`, `plan`, `processes`, `aide` and `compliance` print exactly
one JSON document on standard output, so a program can read it whole (for
example `linux-setup processes --json | jq .findings`). What their script
writes for a person while it runs goes to standard error. For `processes`
and `compliance`, a report that is missing gives
`{"findings": [], "info": "no report yet"}`, one that is not JSON
`{"findings": [], "error": "the report <path> is not JSON"}`, and the exit
code is the script's. Without `--json`, their script's lines and a summary
of the report go to standard output.

`aide` runs `check-aide.sh` the way the daemon runs it for the GUI's AIDE
Check: the script writes its report to a file of its own, which is removed
after reading; the report of the weekly timer
(`/var/lib/linux-setup/reports/aide_report.json`) stays as it is. Without
root it checks nothing: it says that it needs root (with `--json` also as
`{"findings": [], "error": "..."}`) and ends with exit code 2. As root its
exit code is the script's:

| Exit code | Meaning |
|-----------|---------|
| 0 | No differences to the AIDE baseline |
| 1 | Differences (`aide.changes_detected`), or a check that gave no result the script recognizes (`aide.check_failed`, AIDE's message as its detail, for example without a baseline) |
| 2 | Not run: no root (from the CLI; `check-aide.sh` never gives 2) |
| 3 | AIDE is not installed (the script's message as `error`) |

A run that gave no exit code (the script is missing, or it ran out of time
after 10 minutes) ends with 1. With `--json` the document is the script's
report with its exit code added as `returncode`; the details of the
findings (the numbers of added, removed and changed entries, or AIDE's
message) are only there, the summary without `--json` names severity and
title.

## Core scripts (`scripts/`)

| Script | Function |
|--------|----------|
| `provision-security.sh` | Modes: `audit`, `harden`, `fix`, `plan` (idempotent) |
| `verify-security.sh` / `verify-security-json.sh` | Human-readable / JSON verification |
| `verify-processes.sh` | Process snapshot analysis (allowlist support) |
| `check-aide.sh` | AIDE check → findings JSON |
| `compliance-scan.sh` | oscap eval → findings JSON (`--parse-only` for existing results) |
| `rollback.sh` | `--list` / `--restore` (sshd validated before reload) |
| `check-ssh-key-login.sh [USER]` | Can USER (default: the invoking user) log in over SSH with a key? Changes nothing; prints one line, `yes: ...`, `no: ...` or `cannot tell: ...` with the reason; exit 0 for yes, 1 otherwise, 2 for a usage error. Needs root for `sshd -T`; reads the key files with USER's ids. Says yes only in the plain case, see the SSH baseline in the [Hardening Guide](Hardening-Guide.md). harden applies the SSH baseline only on yes |
| `install-security-timer.sh` | The daily check alone (`make install-timer`); `harden` installs it too |
| `install-falco.sh`, `install-aide.sh`, `install-openscap.sh`, `install-usbguard.sh` | Component installers (openscap/usbguard opt-in) |
| `linux-setup-ui.sh` | TUI menu |

## Provision modes

```bash
bash scripts/provision-security.sh plan --profile server     # preview, no root
sudo bash scripts/provision-security.sh audit --quick        # read-only, without chkrootkit
sudo bash scripts/provision-security.sh harden --profile server
sudo bash scripts/provision-security.sh fix --fix firewall.disabled
```

`audit` changes no configuration (checks + Lynis + chkrootkit + process
snapshot + report); it writes its log, JSON and report, and installs `jq`
first when `jq` is missing. `--quick` gives it one meaning: the audit leaves the chkrootkit run
out. `harden` provisions and runs no scanner; a repeated harden skips the
setup steps whose effect is still fresh, see
[What harden skips, and what always runs fresh](Hardening-Guide.md#what-harden-skips-and-what-always-runs-fresh).
`fix` applies only the targeted fix.

`harden` is the one way linux-setup installs its security stack:
`make harden`, `make install-stack` and the TUI's install entry run it.

`harden` applies the SSH baseline only when `check-ssh-key-login.sh` says
that the invoking user can log in over SSH with a key, asked before the run
changes anything and again just before the SSH step, each time within 60
seconds (an answer that does not come in time is "cannot tell"). Otherwise
the run does not touch SSH and records the finding
`ssh.baseline_not_applied` (high, unfixed, no automatic fix) with the user,
the reason and what to do; the run goes on and exits 0. A drop-in of an
earlier run stays in place and in force, and the finding says so. When
`sshd -t` refuses the configuration before the drop-in, or with it, harden
does not reload sshd, leaves the drop-in as it was before the run and
records the same finding, saying which of the two `sshd -t` refused. Without
an SSH server the same id is an info finding with status ok. The fix for
`ssh.password_auth_enabled` below asks the same check. See the SSH
baseline in the [Hardening Guide](Hardening-Guide.md).

## JSON outputs

| Report | Path |
|--------|------|
| Provision run | `/var/log/linux-setup/provision-security_*.json` |
| Verification | `~/tmp/linux_setup_security_report.json`; `verify-security.sh` run as root (the daily timer): `/var/lib/linux-setup/reports/security_report.json` |
| Process check | `~/tmp/linux_setup_processes_report.json` |
| AIDE check | `~/tmp/linux_setup_aide_report.json`; run as root (the weekly timer): `/var/lib/linux-setup/reports/aide_report.json`; `linux-setup aide`, the GUI's AIDE Check and the TUI's aide: a file of their own, removed after reading |
| Compliance | `~/tmp/linux_setup_compliance_report.json` |
| Backend state | `/var/lib/linux-setup/state/latest.json` |

All findings share the schema `id`, `title`, `severity`, `status`, `source`
(sources: lynis, processes, ufw, sysctl, ssh, updates, apparmor, usbguard, aide, openscap, scan,
services, packages, auditd, baseline, falco, settings).

## Fixable findings (issue #128)

Only these findings have an automatic fix (GUI "Apply Fix" / "Apply All
Fixes", CLI `fix <id>`); all others are informational:

- `ssh.password_auth_enabled`: the baseline check reports it when the effective sshd configuration (`sshd -T`) allows password login. The fix sets `PasswordAuthentication no` in `/etc/ssh/sshd_config` after a backup, validates with `sshd -t` and reloads sshd only when `sshd -T` then reports `passwordauthentication no`. `sshd -t` needs the directory `/run/sshd`, which the SSH service creates when it starts: when it is missing, the fix creates it first (owner root, mode 0755) and never removes it. When another file of the sshd configuration, such as a drop-in in `/etc/ssh/sshd_config.d`, keeps password login on (sshd takes the first value it reads, and the drop-ins come first), sshd_config is restored, sshd is not reloaded and the fix is reported as not applied, naming that drop-in. sshd is reloaded through the SSH unit the host has, `ssh.service` or `sshd.service`, whichever runs; where neither runs, nothing is reloaded and sshd reads the change when it starts. A reload that fails restores sshd_config and reports the fix as not applied. On a host reached over SSH only with a password the fix ends that access, so it asks `check-ssh-key-login.sh` first, for the invoking user, as `harden` does. Without a yes it changes nothing and is reported as not applied ("Left out: ..."), with the check's answer, what applying it would mean and how to apply it deliberately; the run JSON then carries that text as `fix_consent`. The only way to apply it all the same is `sudo linux-setup fix ssh.password_auth_enabled` on a terminal: the CLI shows the text and asks again, and on yes runs the fix once more with the text it showed (in `LS_SSH_FIX_CONSENT`). The fix asks the check again then and is applied only when its answer still gives the same text; an answer that changed in between leaves it out again. *Apply All Fixes* and `--yes` never give this consent.
- `firewall.disabled`: adds the UFW rule for the SSH server's port, then enables UFW; not applied when the rule cannot be added or UFW is not active afterwards. The port comes from the SSH server's effective configuration (`/run/sshd`, which `sshd -T` needs, is created first when it is missing); when sshd prints no configuration, the port is unknown, no rule is added and UFW is not enabled. Each UFW file the fix changes is backed up first, as in `harden`
- `lynis.KRNL-5830` — notes that a reboot applies kernel patches

## Consent on the CLI (issue #86)

- `plan` is the read-only preview; it exits with code 1 when the preview
  failed (the error goes to stderr, `--json` still prints the document).
- `harden`/`fix` on interactive terminals show the plan and ask confirmation
  before applying; `--yes` skips the prompt for automation. Without a
  terminal on standard input (a pipe, cron, a systemd unit) and without
  `--yes` they apply nothing and exit with code 2.
- When the preview of `harden` failed, the error goes to stderr, nothing is
  asked or applied, and the exit code is 1.
- `fix ssh.password_auth_enabled` where the key login check does not say
  yes: the fix is left out, and on a terminal the CLI shows its consent
  text (the check's answer, and that password login over SSH is switched
  off although no working key login was found, so that a machine reached
  only over SSH can no longer be entered) and asks
  `Apply this fix all the same? [y/N]`, with or without `--yes`. Without a
  terminal `--yes` does not give this consent: the fix stays left out, the
  outcome report says how to apply it deliberately, and the exit code is 1.
- After the run an outcome report is printed before the JSON meta.

➡️ For GUI usage, see [🖥️ GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md)

---

## Capability matrix (issue #78)

Which interface reaches which capability (a dash: not offered there). The
CLI column names the subcommand, the TUI column the entry of the TUI's
main menu; every capability has both, and
`tests/python/test_capability_matrix.py` keeps it so:

| Capability | CLI (`linux-setup …`) | GUI | TUI |
|------------|----------------------|-----|-----|
| Audit | `audit [--quick]` | Run Full Audit, Run Quick Audit (`--quick`) | audit, audit-quick (`--quick`): after a yes/no, `provision-security.sh audit` as root through sudo with the profile picked under plan; output on the terminal while it runs, then a box with how it ended and one with where the report is. verify: the baseline verification only, no Lynis or chkrootkit |
| Preview / plan | `plan [--json]` | shown before Apply | plan: the CLI's `plan` for the profile picked there (desktop, server or minimal), in a box that scrolls, without root |
| Harden | `harden [--yes]` | Apply All Safe Fixes (consent) | install: the preview of the profile picked under plan (desktop until then), then a yes/no, then `provision-security.sh harden --profile P` as root through sudo; a preview that failed asks nothing and runs nothing; output on the terminal while it runs, then a box with how it ended |
| Targeted fix | `fix <id> [--yes]` | Apply Fix per finding (consent) | fix: the findings of the last run (the CLI's `latest`, read as root) that have an automatic fix; for the picked one the CLI's consent text, a yes/no, then the CLI's `fix <id> --yes` as root through sudo. apply: installs the missing packages and enables and starts the stopped services that the verification JSON names |
| Process check | `processes [--json]` | Check Processes | processes |
| AIDE check | `aide [--json]` (as root) | AIDE Check | aide: after a yes/no, `check-aide.sh` as root through sudo; a box with how it ended, what the script said and its findings |
| Compliance scan | `compliance [--json]` | Compliance Scan | compliance |
| Rollback | `rollback list / restore` | Backups browser (consent) | rollback: the list, as root through sudo. restore: a backup of the list with the file it goes back to, a yes/no, then `rollback.sh --restore` as root through sudo; what rollback.sh refuses is shown as refused |
| Profile | `plan`, `audit`, `harden` with `--profile P` (desktop without it); `config set profile.default P` sets the GUI's default profile | Settings dialog: Default profile (desktop, server, minimal), used by the preview, the audits and Apply All Safe Fixes | plan: picks the profile (desktop, server or minimal) of the preview, of install and of the audits, desktop until then. settings: `profile.default` through the CLI's `config set`, the GUI's default |
| Settings | `config list/get/set` | Settings dialog | settings: the CLI's `config list`; a picked setting gets a new value through the CLI's `config set`, and a value the CLI refuses is shown as refused |
| Latest report | `latest` | loads on start | summary: the last run as the CLI's `latest` reports it (read as root), in the words the CLI prints after a run. verify-summary: the last verification JSON |

Root changes from the GUI go through the daemon: the GUI asks for explicit
consent, the daemon requires polkit, and `Harden` also needs the preview of
its plan (#86). The CLI and the scripts do not go through the daemon or
polkit; they make root changes only when they run as root.

---

🧭 **Navigation:** ⬅️ [Previous: Supported Distributions](Supported-Distributions.md) · 🏠 [Home](Home.md) · ➡️ [Next: Configuration & Profiles](Configuration-&-Profiles.md)
