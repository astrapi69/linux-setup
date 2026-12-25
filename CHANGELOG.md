# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-25

The first release. Until now linux-setup was used from a checkout and had no tag; an entry 1.0.0 of
2026-12-19 that stood in this file named a release that never took place, and this entry replaces it. The
release holds the provisioning script (`audit`, `harden`, `fix`, `plan`), the verification scripts, the
D-Bus daemon, the GUI, the CLI, the TUI and the systemd units. The groups below describe it against the
section 0.1.0 below, and so include the changes that the branch `main` already held before this release;
of the parts that existed then in a first form (the GUI, the CLI, the TUI, the daemon), Added names what is
new in them. Development is paused after this release, see the README, and there is no support, see
SECURITY.md.

### Breaking Changes

A system set up from an earlier checkout meets these changes of behaviour:

- **Python 3.10**: the project asks for Python 3.10 or newer (3.9 before), which the GUI's toolkit in the
  version of the lock file needs.
- **One way to install**: `make install-stack` runs `provision-security.sh harden` with the profile desktop,
  the same as `make harden`, and the TUI's "Install Security Stack" runs harden with the profile picked in
  the TUI (desktop by default) after showing its plan; `scripts/install-security.sh` is removed. Until now
  these two entries installed a smaller stack without the sysctl and SSH baselines, AIDE and the daemon
  (PRs #208, #216).
- **Harden runs no scanner**: `harden` no longer runs Lynis and chkrootkit. They belong to `audit`, and a
  harden run says so among its findings (`scan.not_run_in_harden`). `audit` runs chkrootkit, limited to 120
  seconds; `audit --quick`, which the GUI's Run Quick Audit uses, leaves it out (PRs #152, #171,
  issue #151).
- **CLI, consent**: `linux-setup harden` and `linux-setup fix <id>` apply only after consent on a terminal or
  with `--yes`. Run where standard input is no terminal (a pipe, cron, a systemd unit) and without `--yes`,
  they apply nothing, say so in one line on stderr and end with exit code 2; a caller that runs them
  unattended must pass `--yes`. When the preview of `harden` carries an error, the error is printed, nothing
  is asked and nothing is applied (exit code 1). `linux-setup plan` ends with exit code 1 when its document
  carries an error (PR #184).
- **Rollback, restore**: a restore copies a backup back onto the file it was taken from, and nothing else.
  `rollback.sh --restore`, `linux-setup rollback restore` and the GUI take the backup by its name as `--list`
  prints it (a file directly in the backup directory, not a link, not a path) and as the target one of the
  files linux-setup backs up; the backup must be one of that file. Anything else is refused before a file is
  copied, with exit code 2 (the GUI shows the refusal): a refused name or target with one line on stderr
  that says why, a wrong call of `rollback.sh` with its usage, `linux-setup rollback restore` without BACKUP
  and TARGET with one line. The first argument is the backup's name, no longer its path (PR #191).
- **Profiles**: a profile is given by its name, the file name in `security/profiles` without `.conf`: 1 to 64
  ASCII letters, digits, `_` and `-`, the first a letter or digit. The script stops with "Not a profile
  name", the CLI exits 2, and the daemon's Preview, Audit and Harden answer with
  `org.freedesktop.DBus.Error.InvalidArgs`, each before anything runs (PR #181).
- **Daemon and GUI start**: `backend` is a Python package, as `gui` already was. The daemon runs as the
  module `backend.linux_setupd` of the installed tree (the unit sets
  `WorkingDirectory=/usr/local/lib/linux-setup`); a manual start is
  `cd /usr/local/lib/linux-setup && sudo venv/bin/python -m backend.linux_setupd`. From a checkout without
  poetry the GUI still starts with `python -m gui.app` in the repository root. The entry point
  `linux-setup-gui` and the start of the CLI as a file stay as they were (PR #172, issue #146).
- **Daemon, authorization**: the daemon asks polkit before every method except `Version` and `RunOutput`,
  for one of two actions. `org.astrapi.linux-setup.read` stands for the methods that read the state or run
  an audit or a check (`Preview`, `GetLatest`, `GetSettings`, `ListBackups`, `ReadBackup`, `Audit`,
  `ProcessCheck`, `AideCheck`, `ComplianceScan`), `org.astrapi.linux-setup.manage` for the methods that
  change the system (`Harden`, `Fix`, `RestoreBackup`, `SetSettings`). Both ask an administrator in an active
  session (`auth_admin_keep`); who is authorized for manage is authorized for read. A call counts as
  authorized only when polkit answers "authorized"; every other outcome ends it with
  `org.freedesktop.DBus.Error.AccessDenied`. polkit asks for a password only for a call that allows it (the
  D-Bus message flag `ALLOW_INTERACTIVE_AUTHORIZATION`), which the GUI sets for every call a click starts
  and for the load of the last run when the window opens; a client that does not set the flag is served
  while polkit still keeps its authorization and gets `AccessDenied` otherwise. In the GUI the
  authentication dialog can therefore appear at start and before the plan is shown; a refused or cancelled
  authentication shows as an error card in the main window and as a message in the settings dialog
  (PRs #180, #189, #213, #224).
- **Daemon, one run at a time**: the daemon answers while a script runs. Audit, Harden, Fix, the checks, the
  restore and the preview run in worker threads, so other calls (the last result, the settings) are answered
  meanwhile. A call that would start a second run of the same kind ends at once with the new error
  `org.astrapi.LinuxSetup1.Error.InProgress` and starts nothing, instead of queuing behind the first; Audit,
  Harden, Fix, a restore and a change of the settings count as one kind, each check, the preview and the
  listing of the backups as a kind of its own (PR #199).
- **Settings, mail recipient**: `mail.recipient` is empty (no mail) or one e-mail address (ASCII letters,
  digits, `.`, `_`, `+`, `-` before one `@`, then a host name; at most 64 characters before the `@` and 254
  in all). The daemon's `SetSettings` answers `InvalidArgs` before anything is saved. A stored value that is
  not an address is read as empty; `harden` then writes no recipient and reports the finding
  `settings.mail_recipient_invalid` until the recipient is set again (PR #192).
- **Process check, names**: a name in the process allowlist or among the expected listeners stands only for
  the program of that file name installed in a directory only root can write (the process name must be the
  executable's file name, its first 15 bytes). In the process allowlist a path stands for that executable;
  for a script run by an interpreter, or a program that runs under another name than its file, give the
  executable's path there (PR #183).
- **SSH, password login fix**: the fix for `ssh.password_auth_enabled` first asks the key login check (see
  SSH baseline under Added). Without a yes it is left out, in the GUI, in "Apply All Fixes" and in the CLI
  alike; of these, only `sudo linux-setup fix ssh.password_auth_enabled` on a terminal applies it then,
  after showing the check's answer and asking again (PR #230).
- **Daily check, exit codes**: `verify-security.sh` ends with 0 when its check ran, whatever it found (1
  before, on findings), so `security-check.service` no longer counts as failed on a finding. It ends with a
  code above 1 when the check did not finish: 2 when no fresh report was written, 3 without python3.
  `verify-security-json.sh` keeps exit code 1 for findings (#133, PRs #134, #155).
- **Earlier timer layout**: three competing timer designs became one daily design (#69, PR #89). On a
  system that still has the units and launchers of the earlier layout (`linux-setup-audit.timer`, its
  service and the two launchers in `/usr/bin`), `harden` stops and disables the timer and the service, backs
  up and removes each of the four files and reloads systemd once; `audit` reports them as
  `setup.earlier_units_present` and changes nothing, `plan` lists each removal. A leftover
  `/opt/linux-setup` is reported as `setup.earlier_tree_present` and never removed (PR #179).

### Added

- **Plan**: `provision-security.sh plan` computes, without root, what harden would do for a profile and
  writes it as JSON; `linux-setup plan`, the TUI and the GUI's consent dialog show it. Without root the plan
  cannot say whether key login over SSH is confirmed (#86).
- **Profiles**: `desktop`, `server` and `minimal`; `minimal` leaves Falco and AIDE out, `server` denies
  outgoing traffic except DNS, HTTP, HTTPS and NTP (#71, #73, PR #93).
- **Kernel settings**: a sysctl baseline following dev-sec os-hardening, installed and verified (#65,
  PR #83).
- **SSH baseline**: a drop-in following dev-sec ssh-hardening that switches off password login and root
  login over SSH, validated before the reload (#66, PR #84). `harden` applies it only where the new
  `scripts/check-ssh-key-login.sh` confirms key login over SSH for the invoking user, the user behind `sudo`
  or the caller of the GUI. It runs that check before the run changes anything and again right before the
  SSH step; unless both confirm key login it leaves SSH exactly as it is, and the finding
  `ssh.baseline_not_applied` says why and what to do. The plan and the consent dialog say what the baseline
  means in a line `Note: ...` under the action. `sudo bash scripts/check-ssh-key-login.sh [USER]` prints the
  answer (yes, no or cannot tell) with its reason (PRs #187, #211).
- **SSH, audit**: the audit reports `ssh.kbd_interactive_with_pam` when sshd allows keyboard-interactive
  login with `UsePAM yes`, which keeps password login over SSH possible even with `PasswordAuthentication
  no`, and `ssh.config_unreadable` when the SSH server's configuration cannot be read. The audit,
  harden's firewall step and the SSH password fix read the effective configuration in one place, `sshd -T`
  first and `sshd -G` where sshd has it; the key login check reads it with `sshd -T` only (PRs #202, #228).
- **Automatic updates**: unattended-upgrades installed and enabled, verified through apt-config (#67,
  PR #85).
- **Falco**: `harden` installs the package, the local rules and the service (#68, PR #87). The audit and the
  daily check report Falco's alerts of priority warning and above of the last day (of the last week with
  the weekly schedule) as one finding, `falco.alerts`: the count, the highest priority, the rules that fired
  most (when Falco writes JSON) and the `journalctl` command to read them (PR #203).
- **AIDE**: a tuned configuration, the baseline, `check-aide.sh`, the weekly `aide-check.timer` and a GUI
  action (#75, PRs #90, #105). `harden` takes the baseline as its last step. A later `harden` renews it at
  its end only when its own run changed a package or something below the trees AIDE watches, when it cannot
  tell whether it did, or when there is no baseline yet; before a renewal it records what the check finds
  against the old baseline (`/var/lib/linux-setup/reports/aide_pre_renew_report.json`) and lists what it
  found as `aide.baseline_renewed`, otherwise the baseline stays and the run records `aide.baseline_kept`.
  A renewal and a check exclude each other: a check that finds a renewal running does not run and says so
  (exit code 4). Changes made outside `harden` are accepted with `sudo bash scripts/install-aide.sh
  --renew`. A check as root writes its report where the audit of a user reads it (#112, PRs #117, #163,
  #249).
- **AppArmor**: `harden` installs and enables AppArmor; the audit reports when it is not enabled or
  profiles are in complain mode (#72, PR #91).
- **Process check**: `verify-processes.sh` reports processes that run from a temporary directory or from a
  deleted file or a file no package owns, shells started by a daemon, root processes outside the system
  directories and listeners that are not on the expected list; an allowlist exempts known processes. Its
  findings are part of a run's JSON, of `latest.md` and of the GUI, and `make verify-processes` runs it
  (#58, PRs #59, #60). Control characters in a process name or an executable path are reported, and names
  and paths in the findings are shown escaped (PR #183).
- **Backups and rollback**: `harden`, the fixes, a change of a System setting and the firewall and auditd
  installers copy a configuration file to `/var/backups/linux-setup` before they rewrite it, and
  `rollback.sh` lists the backups and restores one (`make rollback-list`, `make rollback`) (#70, PR #92). A
  file is backed up only when its content changes (the SSH password login fix always backs up
  `sshd_config`), backups of the same second get `.1`, `.2` and so on and never overwrite each other, and a
  backup made through sudo also covers a file only root can read. A restore also applies what it restored:
  the sysctl settings, the Fail2ban jail, the audit rules, the SSH configuration and the timer override, and
  ends with an error when that step fails. A file that did not exist before the first `harden` has no
  backup. The GUI's empty Backups dialog says what is backed up and when (PRs #169, #197, #209, #212, #220,
  #222, #242).
- **Compliance scan**: an optional OpenSCAP scan (CIS, STIG) with a GUI action (#76, PRs #94, #105). The
  daemon checks the profile of a scan, which must have the form of an XCCDF profile id or its short name,
  before anything runs (PR #243).
- **USBGuard**: optional device allowlisting with `install-usbguard.sh` (#77, PR #95).
- **Consent flow**: the GUI and the CLI show the plan and ask before harden and a fix (the CLI skips the
  question with `--yes`). The daemon's `Preview` returns the plan, and `Harden` applies only the plan the
  caller saw and agreed to: a plan that changed in between, or a profile for which no plan can be computed,
  ends with `org.astrapi.LinuxSetup1.Error.PlanChanged` without starting a run. A fix shows what that fix
  does, and whether it backs up the files it changes (#86, PRs #96-#99, #119, #159, #190, #225).
- **Settings**: user and system settings with a checked schema, the daemon's `GetSettings` and
  `SetSettings`, a settings dialog in the GUI and `linux-setup config` for the user settings (#88,
  PRs #100-#102). The System settings, which the settings dialog changes through the daemon, take effect:
  automatic security updates, the timer schedule, the mail recipient, the process allowlist and the expected
  listeners (#109, PR #115). A System setting is stored only once it is applied; when the apply fails the
  stored value stays and the caller gets `ApplyFailed`. The settings file is synced to disk before it
  replaces the previous one (PRs #232, #247).
- **D-Bus daemon**: `harden` installs the daemon: its code and a venv of its own under
  `/usr/local/lib/linux-setup`, owned by root, the polkit policy, the bus configuration and the unit
  `linux-setupd.service`, and restarts it; when the daemon itself runs harden, the daemon restarts itself
  only after the run has delivered its result (#108, #120, PRs #114, #121, #158). Into the venv harden installs dbus-next in the
  one version `packaging/daemon-requirements.txt` names (0.2.3), with `pip install --require-hashes
  --no-deps`; a venv that already holds it gets no install call (PRs #137, #178). The daemon checks what a
  script wrote against the model before it hands it on: a plan that does not match cannot be applied, and a
  run whose findings do not match is shown as "findings unknown", never as all clear (PR #243, issue #146).
- **GUI**: new in the dashboard are Details on the finding cards, "Apply Fix" only on the findings that have
  a fix, "Apply All Fixes" and "Show All Details" (#128, PR #129), a backup browser that restores every file
  `rollback.sh` restores (PRs #105, #223), and the buttons Check Processes, AIDE Check and Compliance Scan
  (#78, PRs #104, #105). "Run Full Audit" beside "Run Quick Audit" runs the audit with chkrootkit (PR #194).
- **GUI, a run while it goes on**: the window shows a run's output and its state, for the audits, harden, a
  fix, the checks, the preview of Apply All Safe Fixes and a restore: the output log fills once a second,
  the status line names the action, the time since its start and its step, and the buttons that start a run
  are disabled until it has ended (one exception stands under Known issues). The daemon has a new method
  `RunOutput` for it, which answers only the connection that started the run and keeps at most 256 KiB of a
  check's latest output in memory (PRs #227, #231, issue #221).
- **GUI, settings that take effect**: "Preview before read-only actions" shows what the daemon will run as
  root and asks before an audit or a check; "Open report after a run" opens the report of an audit, a harden
  or a fix the GUI started when it ends, and "Enable notifications" shows a desktop notification with the
  outcome; "Refresh interval (s)" lets the window ask the daemon for the last run without a password prompt,
  so an audit or harden run from the CLI or the TUI shows up without a click. Each is read when it is used,
  so a change counts without a restart (PRs #217, #240, #245, issue #88).
- **CLI**: the new subcommands `plan`, `processes`, `aide`, `rollback`, `compliance` and `config` beside
  `audit`, `harden`, `fix` and `latest`, and the entry point `linux-setup` (#78, #110, PRs #98, #101, #103,
  #118, #244).
  `linux-setup aide` needs root (exit code 2 without) and ends with 0 for no differences, 1 for differences
  or a check that gave no result, 3 when AIDE is not installed, 4 while a renewal of the baseline runs.
  `processes --json` and `compliance --json` print only the JSON document on standard output (PR #235).
- **TUI**: new entries, with which `scripts/linux-setup-ui.sh` reaches every capability of the capability
  matrix: the plan for a profile you pick, the full and the quick audit, a targeted fix with the consent
  text the CLI shows, the AIDE check, the restore of a backup, the summary of the last run and your
  settings; install now shows that plan first (PRs #216, #229, #234). Tests keep the matrix's CLI and TUI
  columns without a gap.
- **Audit, state of the hardening**: `audit` and the look at the system a `harden` run ends with run the
  checks of the hardening itself (packages, services, sysctl, SSH, automatic updates, AppArmor, AIDE, the
  firewall) and list their findings with those of the process check, and in `audit` with those of Lynis
  (PRs #160, #165).
- **Documentation**: the wiki lives in the repository under `docs/wiki/` (#53, PR #54), with a FAQ on
  scanner false positives, long scanner runs and mail (PRs #138, #139, #144, #175, #206), an "Architecture"
  section in `Development.md` (PR #243) and the same navigation on every page (PR #136).
- **Makefile**: a task runner with `make test`, `lint`, `audit`, `harden`, `verify`, `gui`, `tui` and more
  (#50).

### Changed

- **Harden, repeated runs**: a harden that has nothing to change rewrites nothing it installs, except the
  SSH baseline drop-in (see Known issues). Configuration files, units and the installed code trees are
  written only when they are missing or differ in content, owner or mode; UFW is enabled and its default
  policies are set only when they are not so already; a running Falco is restarted only when harden
  installed the package or changed the rules; `apt update` runs only when the package lists are six hours
  old or older or missing; when an install fails on lists that were not updated, it runs and the install is
  tried once more, and `install-aide.sh` does the same; `rkhunter --propupd` runs only when packages changed since the last one
  or no property database exists. `plan` lists `apt update` and `rkhunter --propupd` as conditional steps
  (PRs #171, #233, issue #151).
- **Harden, installed code**: scripts and units run from `/usr/local/lib/linux-setup`, owned by root, not
  from the checkout (#63, PR #81). `harden` installs `backend/`, `gui/`, `scripts/`, `security/` and
  `packaging/` there as the checkout has them and removes what the checkout no longer has; a harden started
  from the installed tree leaves that tree as it is (#125, PRs #121, #126, #170, #200, #233).
- **Daily check**: one daily timer, `security-check.timer`, runs `verify-security.sh` as root, which covers
  the same baseline checks as the audit. It writes `/var/log/linux-setup/security_check_<date>.log` and a
  JSON report (`/var/lib/linux-setup/reports/security_report.json`), and reports as findings a stopped
  security service (`service.not_running.<unit>`), a missing package (`package.missing.<package>`) and a
  firewall that is switched off (`firewall.disabled`); a masked unit stands in the report's list
  `services.masked` and is not reported as stopped (#111, #112, PRs #117, #154, #155, #164, #166).
- **Log retention**: `harden` installs the logrotate entry, which only `install-security.sh` installed
  before. The daily check logs stay rotated weekly; the log, JSON file and report of each
  `provision-security.sh` run are removed by a monthly rotation (PRs #154, #188).
- **Report of a run**: root writes the run's report beside the run's log and JSON
  (`/var/log/linux-setup/provision-security_<ts>.md`). The copy `latest.md` in the home of the user who
  started the run, from a terminal or from the GUI, is written by a process of that user and is that user's
  own file. A copy that cannot be written is a warning and the finding `report.copy_failed`; the run goes on
  (#130, PRs #135, #188).
- **Fail2ban**: when harden changes the jail, a running Fail2ban reloads it at once; a failed reload is
  reported as `fail2ban.jail_not_reloaded`. `install-firewall.sh` no longer installs a second jail file
  `/etc/fail2ban/jail.d/jail.local` beside harden's `linux-setup.local`; Rollback & Recovery says how to
  remove one an earlier version left (PRs #208, #210).
- **SSH, reload**: harden, the SSH password fix and the restore of an SSH configuration file reload the SSH
  unit the host has, `ssh.service` or `sshd.service`, whichever runs, and create sshd's runtime directory
  `/run/sshd` first when it is missing. A reload that fails is reported: by harden as the finding
  `ssh.baseline_not_reloaded`, by the fix as not applied with `sshd_config` put back, by the restore with
  exit code 1 (PRs #228, #238).
- **Firewall installers**: `install-ufw.sh` (with `UFW_ENABLE=true`) names the direction of each default
  policy, `UFW_DEFAULT_IN` and `UFW_DEFAULT_OUT`, and stops before it changes anything on a value other than
  deny, allow or reject; it and `install-firewall.sh` back up the UFW files first (PRs #220, #226).
- **Configuration template**: `security/config/security.env` no longer sets `EMAIL` and `FALCO_MIN_LEVEL`,
  which nothing read; it sets `CHKROOTKIT_MAIL_TO`. A mail recipient sends no mail by itself: only
  `etc/cron.daily/chkrootkit.sh` reads it, and the FAQ says how to install that script (PRs #206, #208).
- **TUI, services menu**: a unit name typed in is checked against what systemd allows for a unit name
  before anything runs, and a name that passes reaches `systemctl` as one argument (PR #173).
- **Backend structure**: what a finding, a plan, a fix and a setting are stands in one place,
  `backend/core`, persistence in `backend/storage/` and the services in `backend/services.py`; `latest.json`
  and `latest.md` are written atomically. The move itself changed no text, message or setting key
  (PRs #177, #200, issue #146).
- **Dependencies**: the lock file holds PySide6 6.12.1 where it held 6.10.0. Qt's list of supported
  versions (https://doc.qt.io/qt-6/qt-releases.html, read 2026-12-25) names 6.12 as supported and 6.10 as
  ended.
- **Documentation**: the README, SECURITY.md, CONTRIBUTING.md and the wiki were read statement by statement
  against the code and corrected (#55, PRs #56, #57, #107, #193); the wiki's commands that read the daily
  check's log list `/var/log/linux-setup` as root (PR #234); comments and Makefile texts are in English,
  and `bootstrap.sh` is the bootstrap of a development environment.
- **Security policy**: `SECURITY.md` names no supported version any more and promises nothing: no answer
  to a report, no fix, no disclosure process. Until now it named 1.0.x as supported and promised an answer
  within five business days, status updates, a fix and a coordinated disclosure. A report can still be sent
  in private. The software comes without warranty, as the license says, and is used at one's own risk; the
  README says that there is no support, and the contributing pages that an issue or a pull request may stay
  unanswered (PR #251).

### Removed

- `scripts/install-security.sh`; `make install-stack` runs harden instead (PR #208).
- `linux-setup-audit.timer` and the legacy `security_check.sh` (#69, PR #89).
- Support for Python 3.9.

### Fixed

- **Fix action**: the CLI's `fix <id>` and the GUI's "Apply Fix" never reached a fix handler. The result
  of a fix now reaches the caller: the CLI exits 1 and names the reason when a fix was not applied, and the
  GUI shows per fix whether it was applied and why not (PRs #153, #159).
- **Harden from the GUI**: a harden run started through the daemon restarted the daemon while the run was
  still going, which by systemd's rules ends the run (PR #158); started from the GUI or the installed
  `linux-setup` command it stopped at copying the installed tree onto itself (PR #170).
- **GUI, false all-clear**: the dashboard showed "No security findings. System looks good!" whenever it had
  no data. It shows the all-clear only for a completed audit or harden run with an empty findings list
  (PR #159).
- **GUI and CLI, last run**: the dashboard and `linux-setup latest` knew only the runs started through the
  GUI or the CLI. They now also show an audit or harden run started elsewhere (a terminal, make, the TUI)
  when it finished after the last run through the GUI or the CLI (PR #168).
- **GUI and CLI, result of a run**: a run could show the result of another run when two fell into the same
  or the next second. A run now reads the result of that run and of no other (PR #195).
- **GUI, start and dialogs**: the GUI ended with a qasync error when the daemon was not running, and when a
  dialog opened inside a running task; it now says how to install and start the daemon, and its dialogs
  open outside the tasks (#122, PRs #116, #123).
- **GUI, closing the window**: `linux-setup-gui` could end with a qasync error and an exit status other
  than 0 when its window was closed. It now ends when the window is closed, without the error (PR #251).
- **Daemon, polkit**: polkit was defined but never asked (#62, PR #82), and the daemon sent the subject of
  polkit's `CheckAuthorization` in a form the D-Bus library cannot send, so every call that asks polkit
  ended in `AccessDenied` on a real system (PR #237).
- **Firewall and SSH port**: `harden` allowed only the OpenSSH profile (port 22) before it enabled UFW with
  "deny incoming". The ports now come from the SSH server's effective configuration, each gets its rule
  first, and when a rule cannot be added or the ports are unknown, UFW's policies and state are left as
  they are, and so are its rules apart from those added before the failure, with the finding
  `firewall.ssh_rule_missing` (PRs #160, #228).
- **Firewall state**: every `harden` run recorded "UFW firewall enabled" without looking, and neither the
  audit nor the daily check asked UFW for its state. They record what `ufw status` says; the fix
  `firewall.disabled` counts as applied only when UFW is active afterwards (PRs #160, #166).
- **Kernel settings and the firewall**: UFW applies its own `/etc/ufw/sysctl.conf` when it starts and
  switched off settings of the baseline again. `harden` gives every key that UFW's file and the baseline
  share the baseline's value there and keeps the earlier file as a backup; because that file belongs to the
  `ufw` package, unattended-upgrades holds back an update of `ufw` that brings a new version of it until
  the question about the file is answered by hand. A failed `sysctl --system` is reported as
  `sysctl.baseline_not_applied` (PRs #167, #220).
- **SSH, password login**: the finding for password login had no fix, and the only SSH fix belonged to no
  finding. The check reports `ssh.password_auth_enabled`, so the fix is offered; it reports success only
  when sshd's effective configuration shows `passwordauthentication no` afterwards and the SSH unit has
  reloaded, and puts `sshd_config` back, from the backup it took before the change, when another file of
  the sshd configuration keeps password login on (#64, PRs #80, #185).
- **Lynis findings**: an audit took over none of what Lynis reported. The warnings and suggestions are read
  from Lynis' report file: every warning as a high finding, the first ten suggestions as medium findings,
  and one low finding, `lynis.suggestions_not_listed`, with the number of suggestions not listed (PR #156).
- **Audit rules**: `harden` installed its audit rules and never loaded them. It loads them (`augenrules
  --load`), reports `auditd.rules_not_loaded` when that fails, and writes them under one file name,
  `linux-setup.rules` (PR #162).
- **Falco**: the first install could stop at dpkg's question about the rules file, which harden wrote before
  the package (PR #162); the rules used a field that current Falco no longer has (#131, PR #132); the
  detection of the Falco unit failed silently, so the installer tried to enable an alias unit (#141,
  PR #145).
- **AIDE**: the check reported changes after every `harden`, because the baseline was taken in the middle
  of the run (PR #163); the configuration did not load with AIDE 0.19 (#140, PR #142); a check without root
  reported a missing database it could not see (#147, PR #148).
- **Daily check**: it wrote no log file, because systemd did not accept the unit's log path (PR #154); a
  masked unit and the Falco driver units that are not in use counted as stopped services; the AppArmor
  finding "profiles in complain mode" appeared on every run; a report that could not be written ended in
  success (PR #155); a system set up with the profile `minimal` reported Falco as missing (PR #164); the
  lists of its JSON report stayed empty (found during #65, PR #83).
- **Run JSON**: the findings of a harden run were an object, not a list, which broke the backend's contract
  for findings; they are list entries (found during #58, PR #60).
- **Compliance scan (OpenSCAP)**: the installer asked for a package that current Ubuntu no longer has. It
  installs the scanner and the content from the distribution's packages and stops with a clear message when
  the distribution ships no content for the running release, and the scan no longer reports "all pass" when
  no content, no such profile or no evaluated rule was there: it exits 3 and says why (PR #157).
- **Backups and restore**: `harden` overwrote several files without keeping what was there, and
  `rollback.sh --restore` copied a file back and left the running system as it was (PR #169).
- **Settings**: system settings were stored and never applied (#109, PR #115); with the daily schedule,
  harden now removes the timer override the weekly schedule wrote (PR #232).
- **Harden, first run**: a fresh system lacked jq, python3-venv, curl and gnupg, which harden needs; it
  installs them and checks for jq before its first use (#124, PR #126). Run without root it now stops at
  once with "Run as root" (#149, PR #150). `rkhunter --update` is no longer run where `/etc/rkhunter.conf`
  switches it off (`WEB_CMD=/bin/false` or no `WEB_CMD`) (#143, PR #144).
- **Installers**: `install-falco.sh` restarted all three Falco driver unit names and so could start a second
  one; it restarts only the unit it enabled (PR #198). `install-security-timer.sh` keeps the profile harden
  recorded, which it used to drop, and an existing `/etc/linux-setup/security.env` (PR #214).
  `install-jq.sh` runs from any working directory (PR #208).
- **TUI**: the single-component menu runs each installer that is there, where it stopped with "missing" for
  most of them; Cancel in a submenu goes back to the main menu instead of ending the TUI (PR #219).
- **Cron**: the chkrootkit cron script mails only through `/usr/bin/mail`, the program it checks for, and
  runs chkrootkit under a time limit of 30 minutes (PRs #148, #218).

### Known issues

- `install-ufw.sh` and `install-firewall.sh` know SSH only on port 22 and do not read the ports the SSH
  server listens on: `install-firewall.sh` allows 22/tcp and enables UFW in any case, and `install-ufw.sh`
  with `UFW_ENABLE=true` adds a rule for SSH only with `UFW_ALLOW_SSH=true`. On a machine reached over SSH
  on another port, or without that rule, enabling UFW with them ends that access. `harden` and the fix
  `firewall.disabled` read the server's ports; use them there.
- The daemon's interface XML declares a signal `RunCompleted` that the daemon never emits; the caller learns
  the end of its run from the reply of its call or from `RunOutput`, any other client from `GetLatest`.
- GUI: the Apply Fix buttons of the finding cards stay enabled while a restore of a backup runs; a click is
  refused by the daemon with `InProgress`, shown in place of the finding cards, and nothing is changed, but
  the buttons that start a run are enabled again while the restore runs.
- GUI: an unexpected error inside the daemon is shown as the D-Bus library reports it, with the daemon's
  traceback in one line, not as a message written for the user.
- `plan` does not list the creation of sshd's runtime directory `/run/sshd`, which harden makes when it is
  missing, nor the restart of a running Falco, and it names only `apt update` and `rkhunter --propupd` as
  conditional: the other steps harden leaves out when nothing is to change (enabling UFW and setting its
  default policies, the AIDE baseline) are listed as if they always ran.
- CLI: a value that starts with a dash is taken as an option (`linux-setup config set profile.default -h`
  prints the help); write `--` before the key.
- TUI: it does not start with the profile of the setting `profile.default` and uses desktop until a profile
  is picked under plan; and its main menu does not draw its prompt line "Select an action:", while the
  entries are drawn and work.
- An installation is renewed only by a harden started from the checkout; no step renews the whole installed
  tree alone (`install-security-timer.sh` and `install-aide.sh` renew only the scripts of their timers).
- harden does not remove `/usr/local/bin/security_check.sh`, which the timer installer of an earlier
  checkout put there; no unit of this release starts it.
- On a host where sshd's runtime directory `/run/sshd` is missing when harden starts, the key login check
  cannot read sshd's configuration, so that run leaves SSH as it is, creates the directory and reports
  `ssh.baseline_not_applied`; the next harden run, while the directory is still there, can apply the SSH
  baseline.
- The key login check reads sshd's configuration with `sshd -T` only, so on a host where `sshd -T` prints
  nothing it answers "cannot tell" even where `sshd -G` would print the configuration.
- On a host where the SSH baseline is applied, every harden still renews the AIDE baseline, because the
  install of the SSH drop-in counts as a change of the run.
- `make test` ended with an error on a machine that harden had run on (measured twice, after
  `harden --profile desktop` on Ubuntu 24.04): cases of `plan_mode.bats`, `verify_firewall.bats` and
  `verify_processes.bats` failed there, while the same cases pass in CI. The Quick Start lists `make test`
  among its make targets, below its harden step.

## [0.1.0] - previous

The development state before the first release; it was never tagged or published.

### Fixed

- `etc/cron.daily/chkrootkit.sh`: replaced hardcoded external recipient `notice@email.org` with configurable `CHKROOTKIT_MAIL_TO` / `CHKROOTKIT_MAIL_SUBJECT` from `/etc/linux-setup/security.env` (#21/A6)
- `scripts/provision-security.sh`: gate provisioning on mode — audit is read-only, harden provisions once, fix applies targeted fix only (#5)
- `scripts/install-auditd.sh`: use `augenrules --load` instead of `systemctl restart auditd` (refused on Debian/Ubuntu) (#10/C2)
- `security/config/audit.rules`: removed duplicate watches for /etc/passwd, /etc/shadow, /etc/group, /usr/local/bin (#10/D6)
- `scripts/install-security-timer.sh`: install `security_check.sh` to `/usr/local/bin/` and `security.env` to `/etc/linux-setup/` (#10/C6)
- `scripts/ensure_yay.sh`: define missing `log()` helper (#10/B7)
- `scripts/install-epubcheck.sh`, `scripts/ensure_yay.sh`: use `mktemp -d` instead of predictable `/tmp` paths (#10/A4)
- `scripts/detect_os.sh`: check `ubuntu` before `debian` in grep chain (#10/B9)
- `scripts/linux-setup-ui.sh`: avoid `bash -lc` with JSON-derived strings and user input; validate inputs (#10/A7)
- `security/security_check.sh`: write section headers to stdout (not stderr) so they appear in report; match Falco severities with optional brackets (#10/C8)
- `backend/linux_setup_backend.py`: write promised `report_md` under `REPORT_DIR/latest.md`; add `timeout=300` to `subprocess.run` (#10/C10, #10/C7)
- `gui/main_window.py`: escape HTML with `html.escape()` for titles and links (#10/A8)
- `py_script/create_live_usb_dryrun.py`: validate USB target via `lsblk TRAN/RM`; use `subprocess.run` list args instead of `os.system` shell string (#10/A3)
- `dotfiles/.zipping`: use `openssl enc -pbkdf2 -iter 600000`; remove duplicate function; quote variables (#10/A5)
- `etc/logrotate.d/linux-setup`: watch `/var/log/linux-setup/` instead of wrong path (#10/C4)
- `packaging/systemd/`: removed duplicate `linux-setupd.service` and `linux-setup-audit.timer` (#10/C5)
- `.gitignore`: added Python entries (`__pycache__/`, `*.pyc`, `.pytest_cache/`, etc.) (#10/E2)

### Added

- `SECURITY.md`: security policy with reporting procedure (#10/E4)
- `tests/bats/issue10_findings.bats`: RL-002 pin tests for open Issue #10 findings (#10)
- `tests/python/test_issue10_findings.py`: Python pin tests for A3, A8 (#10)

### Changed

- `tests/bats/cron_mail_pin.bats`: flipped assertion to assert `notice@email.org` is no longer hardcoded (#21/A6)
- `tests/python/test_backend_contract.py`: flipped `report_md` assertion to `REPORT_DIR/latest.md` (#10/C10)
