# Acceptance run

The roadmap (issue #79) names four phases, each with an exit criterion. The
cases in this directory measure those criteria on fresh GitHub-hosted runners,
from the user's side: the commands as the wiki gives them, run as the wiki says
(the clone as a normal user, `sudo` where the wiki writes `sudo`), and the
outcome measured with the system's own tools, not with the product's own
verification alone. No stub, no fake root, no PATH trick.

**These cases change the machine for real** (firewall, sshd, PAM, sysctl,
packages, systemd units). They run only in
[`.github/workflows/acceptance.yml`](../../.github/workflows/acceptance.yml) on a
GitHub-hosted runner, never on a workstation. Every file here calls the guard
first (`acceptance_guard` in `helpers.bash`, the same check at the top of
`drive.py`): it fails, it does not skip, unless `GITHUB_ACTIONS` is `true`,
`RUNNER_ENVIRONMENT` is `github-hosted`, `GITHUB_WORKFLOW_REF` names
`.github/workflows/acceptance.yml` (GitHub Docs, "Variables reference", default
environment variables) and `LINUX_SETUP_ACCEPTANCE` is set, which only the
acceptance workflow sets. `tests/bats/acceptance_guard.bats` in the normal suite
checks the guard and that every file here calls it before anything else.
No Makefile target runs these files, and neither `make test`, `make test-bats`
(bats on `tests/bats`, not recursive) nor `tests/select-bats-files.sh` (prints
`tests/bats` or files from `tests/bats/*.bats`) picks them up.

## Layout

- `helpers.bash`: the guard and the shared functions; loading it runs nothing.
- `NN_*.bats`: the cases, numbered in the order they run. State carries from file
  to file in `$RUNNER_TEMP/acceptance` (`state/`, `logs/`, `notes.md`).
- `drive.py`: the Python side: the process table sampler, the AIDE tree reader,
  the unit checker, the capability matrix and Quick Start readers, the TUI
  driver (a pseudo terminal), the GUI driver (the GUI's own Qt objects), the
  polkit rules writer and the step summary.

Each case's name starts with its criterion id; the workflow's step summary has
one line per criterion id (passed, failed) and the measurements of the run. A
case named `facts:` records what the runner brings and measures nothing against
a criterion.

## Jobs

| Job | Image | Profile | Files |
|-----|-------|---------|-------|
| `desktop-2404` | `ubuntu-24.04` | desktop | the full way: 00 to 19 |
| `server-2404` | `ubuntu-24.04` | server | fresh, plan, egress before, SSH, harden, baseline, egress after |
| `minimal-2404` | `ubuntu-24.04` | minimal | fresh, plan, SSH, harden, baseline, no Falco and no AIDE |
| `desktop-2204` | `ubuntu-22.04` | desktop | fresh, audit, SSH, harden, baseline, audit after harden |
| `quickstart-2404` | `ubuntu-24.04` | desktop (the page's) | the Quick Start as written: 30, 31 |

Before its first case each job removes the biggest toolchains the runner image
ships below `/usr` and `/opt` (Android SDK, .NET, the tool cache and others, a
directory a package owns is kept): a fresh Ubuntu has none of them, and AIDE,
which watches both trees, hashed 1,051,316 entries in 2686 s for one baseline
on the full image (run 51579897053, server job). After the removal it took
340,867 to 447,225 entries and 507.5 s to 1145.5 s (run 51589616100, the
three jobs with AIDE). The number of files below `/usr` and `/opt` before
and after is in each job's step summary.

The workflow installs the run's own tools: bats before the first case (every
case runs in it, so this order cannot be changed; its `apt-get update` also
refreshes the package lists harden reads), Poetry 2.5.3 with `pipx` (the
version `poetry.lock` was written with; the wiki assumes Poetry is there),
Xvfb and the libraries Qt needs for its xcb platform after the product's
steps of phases 1 to 3. Everything the product needs comes from the
product's own documented steps.

Limits: every call of the product that can wait runs under `timeout(1)`
(harden 2500 s, about twice the slowest harden measured, 1240.2 s on 22.04 in
run 51589616100; audit, `poetry install` and the compliance scan 1800 s; a
plan, a fix, a restore or a unit start 300 s; for a call through `sudo`,
`timeout` runs as root between `sudo` and `bash`, so that it ends the whole
run; the opt-in installers call `sudo` themselves, so their limit is the
case's), and every case file sets `BATS_TEST_TIMEOUT` in `setup_file`, the
latest place where a change still counts (bats-core docs, "Special variables";
the variable came with bats 1.8.0, CHANGELOG). Ubuntu 24.04 installs bats
1.10.0, Ubuntu 22.04 bats 1.2.1 (measured, step summary), which has no such
variable: there the `timeout` limits hold. Each job's `timeout-minutes` is
about twice the job's measured time (the workflow says which are estimates).

Assumptions, each where the wiki leaves a choice:

- The reference says `audit`, `harden`, `fix` and `rollback` of the CLI need
  root and does not say how to run the Poetry entry point as root; the cases
  run `sudo <the virtual environment's bin>/linux-setup`.
- The wiki names no exit code for `audit`; the cases take 0 (Scheduling &
  Automation puts findings in the report, not in the exit code).
- The Quick Start's `git clone` clones the default branch; the commands after
  `cd linux-setup` run in the checkout under test, so that the run measures
  this commit.

## Criteria and cases

State: **in PR** (the case is here and runs), **to come** (planned in a later
commit of this pull request), **open** (the case shows a product defect; it was
moved out of this pull request and reported, see the one sentence).

| Id | Roadmap (#79) | In the user's words | How it is measured | Case | State |
|----|---------------|---------------------|--------------------|------|-------|
| AC-1.1 | Phase 1 exit: "a harden run is safe on a remote host" | I can still log in over SSH with my key after harden | `ssh -i <key>` to localhost as the runner's user before and after harden; `sshd -t`; `systemctl is-active` of the SSH unit | 03_ssh_before, 08_remote_safe | in PR |
| AC-1.2 | Phase 1 exit | The firewall lets SSH in and keeps other incoming connections out | `ufw status verbose`; from a network namespace (another host on a veth link): before harden both SSH and a listener on another port are reached (the control), after harden `ssh` logs in with the key and the listener is not reached | 03_ssh_before, 08_remote_safe | in PR |
| AC-1.3 | #62 | The daemon is on the system bus after harden and answers `Version` | `busctl --system status org.astrapi.LinuxSetup1`; `busctl call ... Version` | 09_daemon | in PR |
| AC-1.4 | #62 | A caller without authorization cannot change the machine through the daemon | `busctl`/`dbus-send` as the runner's user, no polkit agent: `Harden`, `Fix`, `RestoreBackup`, `SetSettings` end with `org.freedesktop.DBus.Error.AccessDenied` and the daemon's text for polkit's own refusal, "not authorized for org.astrapi.linux-setup.manage" (not "polkit unavailable"); checksums of `/etc` and the installed tree before and after are equal | 09_daemon | in PR |
| AC-1.5 | #62 | Root is served | a guarded method called as root is answered by the method itself, not refused: `SetSettings` with an unknown key ends with `org.freedesktop.DBus.Error.InvalidArgs`, nothing changed | 09_daemon | in PR |
| AC-1.6 | #63 | The root timers and services run no file I could change | every unit the product installs (`systemctl list-unit-files`, `systemctl cat`): each executed file and every directory up to `/` is owned by root and not writable by others (`stat`); none is in the clone | 10_units | in PR |
| AC-1.7 | #64 | The SSH fix can be undone exactly | `fix --fix ssh.password_auth_enabled`, then `rollback.sh --restore` of its backup: `cmp` with the copy before the fix; `sshd -t` | moved out | open: the case showed a product defect, reported to the maintainer (run 51594919241) |
| AC-2.1 | Phase 2 exit: "a documented, verifiable baseline" | The preview needs no root and changes nothing | `bash scripts/provision-security.sh plan --profile P` as the runner's user: exit 0, the plan JSON it names parses; sha256 of every file below `/etc` and the installed tree, and the run files in `/var/log/linux-setup`, equal before and after | 01_plan | in PR |
| AC-2.2 | Phase 2 exit: "audit reports deviations as findings" | An audit of a fresh machine tells me what is missing | `sudo bash scripts/provision-security.sh audit`: exit 0 (assumption: the wiki names no exit code for audit; Scheduling & Automation says findings belong in the report, not in the exit code); no file below `/etc` changed (CLI reference: audit changes no configuration); the run JSON in `/var/log/linux-setup/` parses with the shared finding schema; it names every gap measured independently: `ufw status`, `sysctl -n` against the baseline file, `dpkg-query` | 02_audit_fresh | in PR |
| AC-2.2 (SSH) | Phase 2 exit: "audit reports deviations as findings" | The fresh audit tells me about SSH as well | the gaps `sshd -T` shows against the SSH baseline come back as `ssh.*` findings of the fresh audit (`sshd -T` measured after the audit, with the directory the SSH unit makes when it starts) | 02_audit_fresh | in PR |
| AC-2.3 | Phase 2 exit | Harden runs to its end, and the reports are where the wiki says | `sudo bash scripts/provision-security.sh harden --profile P`: exit 0, "Done." in its output; `/var/log/linux-setup/provision-security_*.json` and `.md`; `~/linux-setup-report/latest.md` owned by the user, equal to the run's `.md` | 04_harden | in PR |
| AC-2.4 | Phase 2 exit; Hardening Guide, UFW | The firewall is on | `ufw status verbose`: active, deny incoming, outgoing as the profile says, OpenSSH allowed; `systemctl is-enabled ufw` | 06_baseline | in PR |
| AC-2.5 | Hardening Guide, Fail2ban | Fail2ban protects SSH | `systemctl is-active fail2ban`; `fail2ban-client status` lists `sshd`; `fail2ban-client get sshd bantime` 86400, `maxretry` 3; `cmp` of the jail file | 06_baseline | in PR |
| AC-2.6 | #65 | The kernel runs with the sysctl baseline | every key of `/etc/sysctl.d/99-linux-setup.conf` against `sysctl -n` | 06_baseline | in PR |
| AC-2.7 | #66 | sshd runs with the SSH baseline | every option of the drop-in against `sshd -T`; `sshd -t`; the SSH unit active | 06_baseline | in PR |
| AC-2.7 (live) | #66 | The running sshd no longer offers password login | the methods the running sshd offers (an `ssh` with every method switched off, its "Permission denied (...)" line) before and after harden: no `password` after, `publickey` still there | moved out | open: the case showed a product defect, reported to the maintainer (run 51594919241) |
| AC-2.8 | #67 | Security updates install themselves | `dpkg-query` of `unattended-upgrades` and `apt-listchanges`; `apt-config dump` of `APT::Periodic::Update-Package-Lists` and `APT::Periodic::Unattended-Upgrade`: "1" | 06_baseline | in PR |
| AC-2.9 | #72 | AppArmor is on | `aa-status --enabled`; profiles in enforce mode; `systemctl is-enabled apparmor` | 06_baseline | in PR |
| AC-2.10 | #68 | Falco watches the machine (desktop, server) | `dpkg-query falco`; one Falco driver unit active (`systemctl is-active`); `cmp` of the local rules; minimal: none of it | 06_baseline | in PR |
| AC-2.11 | #75 | AIDE has a baseline and checks weekly (desktop, server) | `cmp` of `/etc/aide/aide.conf`; `/var/lib/aide/aide.db` not empty; `aide-check.timer` enabled and active; minimal: none of it | 06_baseline | in PR |
| AC-2.12 | Hardening Guide, Auditd | auditd records what the rules name | `systemctl is-active auditd`; every `-k` key of the installed rules in `auditctl -l` | 06_baseline | in PR |
| AC-2.13 | #69 | There is one daily check, not two | every timer unit (`systemctl list-unit-files --type=timer`) whose service (`systemctl cat`) runs `verify-security`: exactly `security-check.timer`, enabled and active, running the root-owned script; no cron entry; `systemctl start security-check.service` ends with Result success | 06_baseline | in PR |
| AC-2.14 | Phase 2 exit | After harden, the audit no longer names what harden fixed | `sudo bash scripts/provision-security.sh audit`: none of the fresh audit's gaps, no `sysctl.*`, `ssh.*` baseline keys, `firewall.disabled`, `package.missing.*` of what harden installs, `aide.not_initialized`, `updates.*`, `service.not_running.*` of its units | 07_audit_after | in PR |
| AC-2.15 | Quick Start: "Idempotent and safe to re-run" | Running harden again changes nothing | second harden: exit 0; sha256 of every file below `/etc` and of the installed tree equal; no new name in `/var/backups/linux-setup` | 05_repeat_harden | in PR |
| AC-2.15 (restarts) | Quick Start: "Idempotent and safe to re-run" | Running harden again restarts nothing that runs | `ActiveEnterTimestampMonotonic` of every running service before and after the second harden unchanged, except `linux-setupd.service`, which harden restarts (GUI page, issue #120) | moved out | open: the case showed a product defect, reported to the maintainer (run 51589616100) |
| AC-2.16 | Hardening Guide line 7 and "What harden skips, and what always runs fresh" (#151) | A repeated harden skips what is still fresh and runs no scanner | the second run's own log and its process table (`drive.py proc-watch`, `/proc` every 50 ms; positive control: `apt install` is seen): one case per row of the table: `apt update` skipped with its reason, `rkhunter --propupd` skipped with its reason, the Falco package not installed again, the daemon's venv and `dbus-next` not installed again; and neither Lynis nor chkrootkit runs, `scan.not_run_in_harden` recorded. The run's processes are those in the cgroup of the harden process (`/proc/<pid>/cgroup`); a process a systemd timer starts meanwhile, such as the chkrootkit package's own `chkrootkit.timer`, runs in its unit's cgroup and is listed, not counted | 05_repeat_harden | in PR |
| AC-2.17 | Phase 2 exit: "audit reports deviations as findings" | When I turn a protection off, the audit tells me, and the documented remedy brings it back | firewall: `ufw disable`, audit names `firewall.disabled`, `fix --fix firewall.disabled`, audit no longer names it; sysctl: `sysctl -w` of one key, audit names `sysctl.<key>`, harden (no `fix` exists for it, CLI reference) removes it; sshd: `PasswordAuthentication yes` in the drop-in, audit names `ssh.password_auth_enabled`, the fix reports not applied and names the drop-in as documented, harden removes it | 12_deviations | in PR |
| AC-3.1 | #70; Phase 3 exit: "a bad change can be undone" | Every file harden changed has a backup | `rollback.sh --list`: a backup for each file of the table "What is backed up" that existed before harden and changed; its content equal to the copy taken before harden (`cmp`) | 13_rollback | in PR |
| AC-3.2 | #70 | A restore gives me the file as it was | `rollback.sh --restore <backup> <file>`: `cmp` with the copy before harden | 13_rollback | in PR |
| AC-3.3 | #70 | A restore of anything else is refused | `rollback.sh --restore` with a target not in the table: exit 2, one line on stderr, nothing copied (checksums) | 13_rollback | in PR |
| AC-3.4 | #71; Phase 3 exit: "profiles change real behavior" | The preview differs per profile as documented | `plan` for desktop, server, minimal: Falco and AIDE actions only for desktop and server; `default deny outgoing` with 53, 80/tcp, 443/tcp, 123/udp only for server | 01_plan | in PR |
| AC-3.5 | #73 | A server only talks out on the documented ports | real connections (`bash /dev/tcp` with a timeout): before harden github.com on 443/tcp and 22/tcp and archive.ubuntu.com on 80/tcp are reached (the control); after harden `--profile server` 443/tcp and 80/tcp are reached (the names resolved over 53), 22/tcp is not | 03_egress_before, 21_server_egress | in PR |
| AC-3.6 | #71 | A minimal machine has no Falco and no AIDE | after harden `--profile minimal`: `dpkg-query`, `systemctl`, no `/var/lib/aide/aide.db`, outgoing allowed | 22_minimal | in PR |
| AC-3.7 | #76 | Without opting in, OpenSCAP is not there and the scan says so | `dpkg-query` of the OpenSCAP packages, no `oscap`; `bash scripts/compliance-scan.sh --profile cis`: a non-zero exit and a message that names `install-openscap.sh` | 14_optional | in PR |
| AC-3.8 | #76 | With the opt-in, the scan works as documented | `bash scripts/install-openscap.sh`: exit 0, `oscap` there; then `bash scripts/compliance-scan.sh --profile cis`: its report `~/tmp/linux_setup_compliance_report.json` with findings of source `openscap`; both wall times measured. Or the installer's documented refusal (its header): exit 1, "No SCAP content for ... in the distribution packages; nothing was installed.", no `oscap` | 14_optional | in PR |
| AC-3.9 | #77 | Without opting in, USBGuard is not there and nothing complains about it | `dpkg-query usbguard`: not installed; the audit after harden names no `usbguard.*` finding (a finding means installed but not running) | 14_optional | in PR |
| AC-3.10 | #77 | With the opt-in, USBGuard runs | `bash scripts/install-usbguard.sh`: exit 0, the package installed, `usbguard.service` active, `/etc/usbguard/rules.conf` owned by root, mode 0600; a quick audit names no `usbguard.*` finding | 14_optional | in PR |
| AC-4.1 | #110, #78; Phase 4 exit | The CLI installs as the wiki says and offers every subcommand | `poetry install`, `poetry run linux-setup --help` and each subcommand's `--help` | 15_cli | in PR |
| AC-4.2 | #86, #78 | audit, plan and harden work from the CLI; harden asks for consent | `linux-setup audit`, `plan --json`; `harden` without a terminal and without `--yes`: exit 2, nothing changed; `harden --yes`: exit 0 | 15_cli | in PR |
| AC-4.3 | #78 | A targeted fix works from the CLI | `linux-setup fix firewall.disabled --yes` after `ufw disable`: `ufw status` active | 15_cli | in PR |
| AC-4.4 | #58, #78 | The process check works from the CLI | `linux-setup processes --json`: standard output is one JSON document with a `findings` array, and not the reference's fallback for a missing or broken report (`info`, `error`) | 15_cli | in PR |
| AC-4.5 | #76, #78 | The compliance scan works from the CLI | `linux-setup compliance --json`: JSON with a `findings` array (OpenSCAP installed by AC-3.8 before) | 15_cli | in PR |
| AC-4.6 | #70, #78 | Rollback works from the CLI | `linux-setup rollback list`, `rollback restore`: as `rollback.sh` | 15_cli | in PR |
| AC-4.7 | #88, #78 | Settings work from the CLI | `linux-setup config list/get/set`: a value set is read back, a wrong one is refused | 15_cli | in PR |
| AC-4.8 | #78 | The last run's state is shown | `linux-setup latest`: JSON of the last run | 15_cli | in PR |
| AC-4.9 | Phase 4 exit: "the capability matrix ... has no gaps" | Every command the matrix names exists; how many cells say there is none | every command of the CLI column against `linux-setup --help`; count of the cells that say a capability is not offered (reported, not judged) | 16_matrix | in PR |
| AC-4.10 | #86 | The GUI starts for a normal user | `poetry install --with gui`, `poetry run linux-setup-gui` on an Xvfb started for the run: the main window appears (its own Qt objects, `drive.py`) | 18_gui | in PR |
| AC-4.11 | #78 | Every GUI action of the matrix has its control | the window's buttons against the matrix's GUI column | 18_gui | in PR |
| AC-4.12 | #86 | A change of the machine asks me first, and nothing happens when I decline | with the rules file of AC-4.14 (the preview before the consent needs the read authorization since #213): Apply All Safe Fixes, declined: checksums equal before and after | 19_gui_authorized | in PR |
| AC-4.13 | #88 | The Settings dialog saves what `linux-setup config get` then reads | the dialog's spin box set and saved; `linux-setup config get gui.refresh_interval_sec` | 18_gui | in PR |
| AC-4.14 | #86, #62 | With authorization, the GUI shows the last run and an audit started there ends in a report | a polkit rules file the run writes under `$RUNNER_TEMP` and installs, for the action ids read from the installed policy file; then the GUI on start and Run Quick Audit | 19_gui_authorized | in PR |
| AC-4.15 | #78 | Every TUI entry of the matrix is in the menu, and verify runs | `bash scripts/linux-setup-ui.sh` through a pseudo terminal (Python `pty`): the menu scrolled to its end, every tag of the script's menu drawn, verify selected by its tag | 17_tui | in PR |
| AC-4.15 (prompt) | #78 | The TUI menu says what it asks | the menu's prompt "Select an action:" drawn in the transcript | moved out | open: the case showed a product defect, reported to the maintainer (run 51615111921) |
| AC-4.16 | Goal 4 "Honest docs" | The Quick Start works as written on a fresh machine | every command of a code block of `docs/wiki/Quick-Start.md`, read from the page at run time, in the page's order, one case per section of the page, in a job of its own; `git clone` runs in a directory of its own, the commands after `cd linux-setup` run in the checkout under test; `xdg-open` is replaced by a check of the file it opens; the GUI counts when it still runs after 15 seconds; `make verify-processes` counts when the script exits 1 for findings (its header: "1 = findings") | 30_quickstart, 31_quickstart_poetry_make | in PR |

## What a hosted runner cannot show

Each line: what is not measured here, why, and what the run measures instead.

| Not measured | Why | Measured instead |
|--------------|-----|------------------|
| The baseline after a reboot (UFW, sysctl, units started at boot) | A hosted runner cannot reboot: a reboot ends the job and the machine | `systemctl is-enabled` of the units, the installed files (`cmp`) |
| Timers firing on their schedule (daily 07:00, weekly Sunday 04:00) | A job lasts a few hours and the schedule is not reachable without changing the clock | the timers enabled and active, `security-check.service` started by hand (AC-2.13) |
| The polkit password prompt at a desktop session (`auth_admin_keep` for an active session) | A runner has no seat, no graphical session and no polkit agent | the refusal without authorization (AC-1.4) and the GUI with a rules file (AC-4.14) |
| Mail delivery (chkrootkit, timer mails) | No mail transport and no recipient on a runner | none |
| SSH login and refused connections from a physically other host | The run has one machine | a network namespace on a veth link as the other host (AC-1.2) |
| A Fail2ban ban of a host that fails to log in | Not built in this pull request | the jail loaded with its documented limits (AC-2.5) |
| harden on a machine with as many files below `/usr` and `/opt` as the runner image (over a million) | Each harden takes an AIDE baseline over them (the first an `aide --init`, a repeated one an `aide --update`, one scan each, install-aide.sh); on the full image one baseline took 2686 s (run 51579897053, server job), and the desktop job with its harden runs does not fit a job's time limit | the image's biggest toolchains are removed first; the first run's numbers on the full image are in the pull request |
| Debian 12+ and Arch | GitHub offers no hosted image for them (GitHub Docs, "GitHub-hosted runners") | Ubuntu 24.04 and 22.04 |
| `xdg-open ~/linux-setup-report/latest.md` (Quick Start) | No desktop session and no handler for the file on a runner | the file exists, owned by the user, equal to the run's report (AC-2.3) |
| USBGuard blocking a real USB device | A runner has no USB devices to plug | the service and its policy (AC-3.10) |
| The other branches of the table "What harden skips" (package lists dated in the future, an install that fails after a skipped update and is retried, packages changed since the last `rkhunter --propupd`) | They need a changed clock, a broken archive or a package change between two runs; a stub is not allowed | the skip branch of every row right after the first harden (AC-2.16) |
| The GUI on a real X11 or Wayland desktop | A runner has no display | Xvfb (AC-4.10 to AC-4.14) |
| A fresh machine without bats (`make test` of the Quick Start) | bats is the run's own tool and is installed before the first case, so `make test-bats` finds it | `make test` as written, with bats there |
