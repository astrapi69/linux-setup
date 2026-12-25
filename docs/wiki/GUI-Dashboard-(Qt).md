# 🖥️ GUI Dashboard (Qt) — Visual Security Control

The GUI runs **without root privileges**. Everything it shows or changes
goes through the D-Bus daemon (`org.astrapi.LinuxSetup1`), which asks
polkit to authenticate the caller for every call except the version and
the output of the caller's own run: for
the action `org.astrapi.linux-setup.read` when the call reads or checks,
for `org.astrapi.linux-setup.manage` when it changes the system (see the
D-Bus interface overview below); system changes also go through the consent flow below. Loading the last run when the window
opens is the first such call, so the authentication dialog can appear at
start.

## 📦 Setup & Launch

```bash
poetry install --with gui
poetry run linux-setup-gui      # or: make gui
```

(Alternative venv: `pip install PySide6 dbus-next qasync`, then `python -m gui.app` from the
repository root; `gui` and `backend` are packages and are imported from there.)

## 🪟 Window layout

- **Status line** (top): while an action runs, its name, the time since
  its start and the step the script is at, for example
  `Running quick audit (1:05): Running Lynis audit`; after it, the result
  summary.
- **Output log** (monospace, read-only): shell-like output of every
  action, timestamped — the same text the commands print on a terminal.
  It appears while the script writes it, see
  [Output while a run goes on](#output-while-a-run-goes-on).
- **Finding cards** (scrollable): severity-colored cards per finding,
  each with a **Details** toggle and, for fixable findings, **Apply Fix**.
  The output log and the cards share the window: drag the border between
  them to give either more room.
- **Button rows** (bottom): all actions, described below. While an action
  runs, the buttons that start one are disabled.

## 🧭 Buttons — full reference

Run Quick Audit, Run Full Audit, Check Processes, AIDE Check and Compliance
Scan change no configuration. While **Preview before read-only actions** is
on (Settings, General tab, on by default), each first shows what will run
and asks; switched off, each starts at once.

### Run Quick Audit
Audit via the daemon (`Audit`, polkit authentication): packages,
services, Falco rules, sysctl/SSH baselines, automatic updates, AppArmor, AIDE database,
plus Lynis and the process snapshot check. As a quick audit it leaves the
chkrootkit run out; **Run Full Audit** runs it. Uses
your **default profile** from Settings. The shell output streams into the
output log while the audit runs, and the status line names the step it is
at; findings render as cards when it has ended. It changes no configuration: it
writes the run's log, JSON and reports, and installs `jq` first if it is
missing.

### Run Full Audit
The same audit without `--quick`, as `linux-setup audit`: the daemon's
`Audit` with `quick` false runs everything Run Quick Audit runs, plus
chkrootkit. The script bounds chkrootkit to 120 seconds (its chkdirs check
can block, issue #147), so a full audit takes up to about two minutes
longer than a quick one. The daemon gives any run 30 minutes, and the GUI
waits for its answer without a time limit. chkrootkit adds no finding
cards: its output goes to the run's log
(`/var/log/linux-setup/provision-security_<time>.log`), which the output
log shows as the run writes it. Profile, finding cards and status line as
for the quick audit. Nothing is changed.

### Check Processes
Snapshot analysis of running processes (`ProcessCheck`): executables in
world-writable dirs, deleted executables, unowned binaries, shells
spawned by daemons, root processes outside system dirs, unexpected
listeners, control characters in a process name or executable path.
Honors the process allowlist and expected listeners from Settings: a
path matches that executable exactly; a name stands for the program of
that file name installed in a directory only root can write (the process
name must be the executable's file name, its first 15 bytes). For
anything else, a script run by an interpreter or a program that runs
under another name than its file, give the executable's path. Names and
paths in the findings are shown escaped (`\t`, `\n`, `\xNN`). Findings
are **informational** (Details, no Apply Fix).

### AIDE Check
File integrity check (`AideCheck` → `check-aide.sh`): compares the
filesystem against the AIDE baseline. Can take a while. If AIDE is not
installed, a clear error card tells you to run `install-aide.sh`.
Changes found → high-severity finding (informational).

### Compliance Scan
OpenSCAP CIS/STIG scan (`ComplianceScan` → `compliance-scan.sh`). The
installer (`install-openscap.sh`) takes the SCAP datastream from the
distribution's content package (`ssg-debderived` on Ubuntu, `ssg-debian`
on Debian) and stops without installing anything when that package has
no datastream for your release. Failed rules
become findings (informational). Without oscap/content you get a clear
error card with the fix hint.

### Backups
Opens the backup browser:
1. Lists backups **with their full path** in `/var/backups/linux-setup/`.
   Backups are created **automatically** before harden, the SSH fix, the
   firewall fix, `install-aide.sh`, `install-auditd.sh`, `install-falco.sh`,
   `install-firewall.sh`, `install-ufw.sh` or a change of a System setting
   changes one of the files listed in
   [Rollback & Recovery](Rollback-&-Recovery.md); you never need to
   create them yourself. With no backup yet, the browser names harden,
   each fix that makes a backup, each of these installers and each System
   setting whose change rewrites a file (Automatic security updates, Timer
   schedule, Mail recipient).
2. Select one → the content is fetched (`ReadBackup`) and shown in the
   restore confirmation via **Show Details** — inspect before restoring.
3. **Restore** (consent) → `RestoreBackup` as root; `sshd_config`
   restores are validated with `sshd -t` and reverted on failure. The
   GUI restores a backup of every file in the table of
   [Rollback & Recovery](Rollback-&-Recovery.md), onto the file it was
   taken of: the daemon's `ListBackups` names that file for each backup
   (the key `targets` beside `backups`), from the same list
   `scripts/rollback.sh` restores (`BACKED_UP_FILES` in
   `scripts/common.sh`). A file in the backup directory that is no backup
   of a listed file is shown, but not restored: the GUI says so.

### Apply All Safe Fixes
Full hardening with the consent flow: polkit authentication for reading →
**Preview** (the plan, nothing applied) → report dialog → explicit
**Apply changes** → polkit authentication for changing → apply → outcome
report. How many password prompts that takes:
[Password prompts](#password-prompts). The daemon binds the consent to the exact
previewed plan (refuses if the plan changed meanwhile). Hardening runs no
scanner: Lynis and chkrootkit belong to the audit, see
[What harden skips, and what always runs fresh](Hardening-Guide.md#what-harden-skips-and-what-always-runs-fresh).

### Apply All Fixes
Applies every **fixable** finding currently shown, sequentially:
consent dialog lists them → polkit → each fix runs in turn, its output
in the output log while it runs and the status line naming which fix of
how many, and is reported as applied or not applied; the firewall fix
backs up the UFW files it changes, as harden does. The SSH password fix
(`ssh.password_auth_enabled`) is applied only when the key login check
confirms that you can log in over SSH with a key; otherwise it is left
out, and its line in the outcome gives the check's answer and how to
apply it deliberately. Apply All Fixes never agrees to it for you.
If none are fixable, an info dialog explains that
informational findings have no automatic fix.

### Show All Details
Expands/collapses the Details section of **all** finding cards at once
(toggles to "Hide All Details").

### Open Full Report
Opens `~/linux-setup-report/latest.md` with your system handler. The
file is owned by you (writable). If it is missing, the GUI falls back to
the backend report under `/var/lib/linux-setup/reports/`.

### Settings
Opens the settings dialog — see the full field reference below.

## 🗂️ Finding cards

- **Title + severity color** (high=red, medium=orange, low=green).
- **Details**: id, severity, status, source, pid/comm/exe (process
  findings), detail text, and whether a fix exists.
- **Apply Fix**: only for the documented fixable set:
  `ssh.password_auth_enabled`, `firewall.disabled`, `lynis.KRNL-5830`.
  Each fix asks consent first; the consent dialog says what it changes
  and whether it makes a backup. While the fix runs, its output appears in
  the output log. The SSH password fix asks the key login
  check before it changes anything: without a yes it is not applied, and
  the message gives the check's answer, what applying it would mean
  (password login over SSH switched off although no working key login was
  found, so that a machine reached only over SSH can no longer be entered)
  and that only `sudo linux-setup fix ssh.password_auth_enabled` on a
  terminal can apply it all the same, after you agree to that text. The
  dashboard cannot give that consent: the daemon's `Fix` takes the fix id
  only.
- All other findings (process, sysctl, SSH baseline, updates, AppArmor,
  USBGuard, AIDE, compliance) are informational — remediation via the
  [Hardening Guide](Hardening-Guide.md) or harden.

## ⚙️ Settings dialog — field reference

### General tab (user-level, no root)
Stored in `~/.config/linux-setup/settings.json`, applied immediately.

| Field | Type | Default | Effect |
|-------|------|---------|--------|
| Default profile | desktop/server/minimal | desktop | profile used by Audit and Apply All Safe Fixes |
| Refresh interval (s) | 5–3600 | 60 | every this many seconds the window asks the daemon for the last run, without a password prompt, and shows it when it has changed |
| Open report after a run | bool | off | on: after an audit, Apply All Safe Fixes, a fix or Apply All Fixes, opens `~/linux-setup-report/latest.md` with your system handler, when that run wrote it |
| Enable notifications | bool | on | on: when a run the GUI started has ended, the desktop shows a notification with its outcome in one line |
| Preview before read-only actions | bool | on | on: Run Quick Audit, Run Full Audit, Check Processes, AIDE Check and Compliance Scan first say what will run and ask; off: they start at once |

**Preview before read-only actions** is read at each click, so a change
saved here counts from the next click, without a restart. The dialog
names the script the daemon runs as root, the profile of an audit and
what the run writes (an audit writes the run's log, JSON and reports, and
installs `jq` if it is missing); *Yes* starts it, *No* starts nothing.

**Open report after a run** and **Enable notifications** are read when a
run has ended, so a change saved here counts from the next end of a run,
without a restart. A run is each audit (quick and full), Apply All Safe
Fixes, a fix from a finding card, Apply All Fixes (one run: it ends after
its last fix), Check Processes, AIDE Check, Compliance Scan and a restore
from Backups. The preview that Apply All Safe Fixes shows before it asks
ends no run.

- The notification says what ran and how it ended: the number of findings
  and the highest severity among them, how many fixes of Apply All Fixes
  were applied, or that the run failed and why. The GUI sends it as your
  user on the session bus to the desktop's notification service
  (`org.freedesktop.Notifications`); it needs no authentication. A desktop
  shows it when such a service runs in the session, as it does in GNOME,
  KDE Plasma and Cinnamon, and in Xfce, MATE and LXQt with their
  notification daemons. A window manager without a notification daemon
  shows nothing; the output log then says that the notification was not
  shown, and why. Switched off, no notification is sent.
- The report opened is only your own copy, `~/linux-setup-report/latest.md`
  in the home of the user the GUI runs as, and only when this run wrote it:
  an audit, Apply All Safe Fixes, a fix and Apply All Fixes write it; the
  checks and a restore write none and open nothing. When the file is
  missing, is not a regular file (a link, for example) or is older than
  the run's start, nothing opens and the output log says why. The daemon's
  copy under `/var/lib/linux-setup/reports/` is never opened by this
  setting; **Open Full Report** still falls back to it.

**Refresh interval (s)** is read each time a refresh is due and when the
Settings dialog closes, so a change counts without a restart. At each refresh the
window asks the daemon for the last run (`GetLatest`) with a call nobody
clicked, which never puts a password prompt on the screen (see
[Password prompts](#password-prompts)). When the last run has changed since
the window showed one, for example after a run from the CLI, the TUI or a
timer, the window shows it as when it opens: the finding cards and the
status line. It refreshes nothing while a run goes on, while a dialog
waits for your answer, or while the refresh before is still pending, and it
does not show the last run of its own audit, harden or fix again over that
run's result. When polkit no longer keeps your authorization, the daemon
refuses the refresh: the window stays as it is, and a refused or failed
refresh writes one line in the output log, and no other until a refresh
succeeds. A click that asks for the password again lets the refresh go on.
The timer stops when the window closes.

Root-change consent (preview + confirm + polkit) is **not disableable**:
Apply Fix, Apply All Fixes, Apply All Safe Fixes, a restore from Backups
and a change on the System tab always show what they change and ask,
whatever any setting says.

### System tab (root-level, via daemon)
Stored in `/etc/linux-setup/settings.json`. Reading them (`GetSettings`)
needs the polkit authentication for reading too; until they are loaded the fields take
no input, and when the authentication is refused or cancelled the tab says
so, shows no values and saves nothing. Changes show **old → new**,
require explicit confirmation, then polkit (`SetSettings`), and are
**applied live**:

| Field | Type | Default | Applied effect |
|-------|------|---------|----------------|
| Automatic security updates | bool | on | writes `/etc/apt/apt.conf.d/20auto-upgrades` (1/0) |
| Timer schedule | daily-07:00 / weekly-sun-03:00 | daily-07:00 | systemd drop-in override for security-check.timer |
| Mail recipient | empty or one e-mail address | empty | `CHKROOTKIT_MAIL_TO` in `/etc/linux-setup/security.env`, read only by `etc/cron.daily/chkrootkit.sh`, which linux-setup does not install |
| Process allowlist | list of paths/comms | [] | merged into verify-processes.sh allowlist; a comm holds only for the executable of that file name in a root-only directory |
| Expected listeners | list of comms | [] | merged into the expected listener set; holds only for the executable of that file name in a root-only directory |

Before a change rewrites `20auto-upgrades`, the timer override or
`security.env`, or removes the timer override, the daemon copies the file
to `/var/backups/linux-setup/` when it is there and its content changes, as
`harden` does, and then puts the new file in place whole, with the owner
and mode the file had. The Backups button restores such a copy; the stored
setting stays as it is, see
[A restored settings file and the stored setting](Rollback-&-Recovery.md#a-restored-settings-file-and-the-stored-setting).

The mail recipient is empty (no mail) or one e-mail address: ASCII letters,
digits, `.`, `_`, `+` and `-` before exactly one `@` (the first a letter or
digit, no empty part between dots), then a domain of ASCII letters, digits
and `-` in labels joined by single dots; at most 64 characters before the
`@` and 254 in all. Any other value is refused. A stored value that does
not pass, from an earlier version or edited by hand, is read as empty;
`harden` does not write it into `security.env` but empties
`CHKROOTKIT_MAIL_TO` there, so no mail goes out, and reports the finding
`settings.mail_recipient_invalid` until the recipient is set again.

A recipient sends no mail by itself: only the cron script named in the
table reads it and mails, and the daily check sends no mail. The field's
placeholder says "No mail unless you install etc/cron.daily/chkrootkit.sh
by hand"; how to install it:
[I set a mail recipient and get no mail](FAQ-&-Troubleshooting.md#i-set-a-mail-recipient-and-get-no-mail).

CLI equivalent: `linux-setup config list|get|set` (user-level).

## 🔐 Consent flow (issue #86)

1. **Preview** — `Preview` asks polkit for `org.astrapi.linux-setup.read`
   (`auth_admin_keep`) and then returns the plan (packages, config
   writes with create/update/unchanged, services, firewall per profile).
   It changes nothing, but the plan is computed as root, so it is not
   shown before that authentication.
   An action can carry a note in words, shown on its own line: the SSH
   baseline's drop-in says that it switches off password login and root
   login over SSH, and whether harden applies it. The daemon makes the
   preview for the caller and checks key login over SSH for that user
   (`scripts/check-ssh-key-login.sh`): the entry shows the drop-in with
   what the check found, or the action `unchanged` with the reason and
   what to do, when harden will leave SSH as it is.
2. **Report + consent** — the plan is shown; nothing is applied before an
   explicit click on *Apply changes*.
3. **Authentication** — `Harden` asks polkit for
   `org.astrapi.linux-setup.manage` (`auth_admin_keep`). The authorization
   for read from step 1 does not hold for it.
4. **Plan binding** — the daemon remembers the previewed plan hash per
   caller; `Harden` refuses if the plan changed since consent, also when
   the answer about key login over SSH changed. Only a plan
   binds: a preview that returned an error keeps no binding (and ends an
   earlier one), and `Harden` refuses when it cannot compute the plan.
5. **Outcome report** — after the run: what was applied, status, findings.

### Password prompts

`auth_admin_keep` keeps an authorization "for a brief period (e.g. five
minutes)" (polkit(8)), and an authorization for manage holds for read as
well (the policy gives manage the annotation
`org.freedesktop.policykit.imply`); one for read does not hold for manage.
So one **Apply All Safe Fixes** asks:

- **twice** when nothing is kept: the preview asks for read, then the
  apply, after *Apply changes*, asks for manage;
- **once**, for manage at the apply, when read is still kept, for example
  from loading the last run when the window opened;
- **not at all** when manage is still kept, for example from a fix or a
  restore a moment ago.

After the apply, manage is kept, so the reads that follow within the keep
period (the report, a check) do not ask again. A cancelled prompt ends the
call with `AccessDenied` and nothing runs; a cancelled first prompt shows no
plan.

A prompt appears only for a call a person started: a click, or opening the
window, which loads the last run. A call nobody clicked, such as a refresh
of the view on a timer, puts no prompt on the screen: it is served while
polkit keeps the authorization, and otherwise ends at once with
`AccessDenied`. See [Who may be asked for a password](#who-may-be-asked-for-a-password).

## 🔌 D-Bus interface (overview)

Which polkit action each method asks for before it does anything (the
table is `AUTHORIZATION` in `backend/linux_setupd.py`; the actions are in
`packaging/polkit/org.astrapi.linux-setup.policy`, both `auth_admin_keep`,
allowed in an active local session only):

| Action | Methods |
|--------|---------|
| none | `Version` (tells only the version) |
| none, answers only the caller of a run | `RunOutput` (the output of the caller's own run, which the caller's authorization for that run covers; see [Output while a run goes on](#output-while-a-run-goes-on)) |
| `org.astrapi.linux-setup.read` | `Preview`, `GetLatest`, `GetSettings`, `ListBackups`, `ReadBackup`, `Audit`, `ProcessCheck`, `AideCheck`, `ComplianceScan` |
| `org.astrapi.linux-setup.manage` (implies read) | `Harden` (plan-bound), `Fix`, `RestoreBackup`, `SetSettings` |

A refused or cancelled authentication ends the call with `AccessDenied`;
the GUI shows it as an error card and writes the error's name and text
into the output log. Contract: `backend/dbus-interfaces/org.astrapi.LinuxSetup1.xml`.

### Who may be asked for a password

The daemon lets polkit show a password prompt only for a call whose D-Bus
message carries the header flag `ALLOW_INTERACTIVE_AUTHORIZATION` (0x4,
D-Bus Specification 0.43: the caller "is prepared to wait for interactive
authorization", and "This flag should not be set by default by client
implementations"). For such a call it passes `AllowUserInteraction` to
polkit's `CheckAuthorization`; for any other it passes no flag. A call
without the flag is served when polkit still keeps the caller's
authorization, and otherwise ends at once with `AccessDenied`, the error of
a refused prompt; no prompt appears. A prompt needs an authentication agent,
which a desktop session runs.

- **The GUI** sets the flag on every call a click starts, and on the load
  of the last run when the window opens. Its client has one call without
  the flag, `refresh_latest`, for a refresh nobody clicked.
- **busctl** sets the flag unless told not to: `--allow-interactive-authorization=`
  "Defaults to "yes"" (busctl(1), systemd 259).

  ```bash
  busctl call org.astrapi.LinuxSetup1 /org/astrapi/LinuxSetup1 org.astrapi.LinuxSetup1 GetLatest
  ```

- **gdbus** sets it only with `--interactive` ("Allow interactive
  authorization", off by default; glib 2.88.0, `gio/gdbus-tool.c`):

  ```bash
  gdbus call --system --dest org.astrapi.LinuxSetup1 --object-path /org/astrapi/LinuxSetup1 \
    --method org.astrapi.LinuxSetup1.GetLatest --interactive
  ```

A client written before this change that does not set the flag is no
longer prompted: it gets `AccessDenied` unless the authorization is kept.
The CLI does not go through the daemon.

A method that starts a script runs it beside the daemon's event loop, so
the daemon answers other calls while it runs. One run at a time changes
the system or writes a run's files: `Audit`, `Harden`, `Fix`,
`RestoreBackup` and `SetSettings` share one guard, and `ProcessCheck`,
`AideCheck`, `ComplianceScan`, `ListBackups` and `Preview` each run once
at a time. A call that finds its kind of run in progress ends at once,
after its authorization, with `org.astrapi.LinuxSetup1.Error.InProgress`
and starts nothing; the GUI shows its text as an error card and writes
the error's name and text into the output log, as it does for every call
that fails. While one of its calls is pending, the GUI disables the
buttons that start a run, so it does not start a second one itself. After a
harden run the guard stays taken until the daemon has asked systemd for
its restart.

The daemon checks what a script wrote against the model before it hands
it on ([Development](Development.md#architecture)). A plan or a check
report that does not match comes back as an error document whose `error`
says where it is wrong, and the GUI shows it as an error card; such a plan
cannot be applied. A run whose findings do not match comes back without
its findings and with `findings_error`, and the dashboard says the findings
are unknown. The profile of `ComplianceScan` must have the form of an
XCCDF profile id or its short name, else the call ends with `InvalidArgs`
before anything runs.

## Output while a run goes on

While a call that starts a run is pending, the GUI asks the daemon once a
second (`RunOutput`, with the byte offset up to which it has read) for
what the run has written since, and appends it to the output log: of an
audit, a harden or a fix what the run's log holds, of the process check,
the AIDE check, the compliance scan, the preview and a restore what the
script has written to its output and its error output, which the daemon
keeps in memory for these runs (at most 256 KiB of the latest output per
run; when a script writes more within one second the GUI misses the
oldest lines of it, and the answer of the call carries the end of the
output). One answer holds at most 64 KiB, cut at the end of a line, so no
line and no character is split; when an answer is full, the GUI asks again
at once. Terminal escape sequences (colors, cursor moves, window titles)
are removed, and of a line that a carriage return rewrites (a progress
counter) the last state is shown. The status line shows the action, the
time since its start and the step the script is at: the last line it
logged as a step (`== text` from `provision-security.sh`,
`[YYYY-MM-DD HH:MM:SS] text` from the scripts that use `common.sh`).

When the call has ended, the GUI fetches what is left, so every line of the
run's output appears once and in order, also for a run shorter than a
second. When the GUI could read nothing while the run went on (a daemon
that does not know `RunOutput` yet, until it is restarted after an update,
or a daemon that went away), it shows what the call's answer carries, as
before: for audit, harden and fix the last 200 lines of the run's log, for
a check or a restore its output, without the lines it has shown already. A harden restarts the daemon two
seconds after its answer, which ends the record of the run; the GUI asks
for the rest right after the answer, and what it cannot read any more it
takes from the answer the same way.

`RunOutput` answers only the connection that started the run: the daemon
knows its caller by the unique name the bus gives each connection and
never gives to another one. Any other caller gets the same answer as a
caller without a run, so it cannot tell whether somebody else's run is in
progress. The daemon keeps the record of a caller's latest run after the
run has ended, until the same caller starts its next run, for at most 256
callers. `RunOutput` asks polkit for nothing: the authorization the caller
gave for the action covers the action's output, which the answer of the
action returns anyway, and a check on every poll would run into the end of
polkit's retention time (`auth_admin_keep`) in the middle of a long run.

Every button that starts a run shows its output while it runs: audit
(quick and full), harden, fix (from a finding card and from Apply All
Fixes), the process check, the AIDE check, the compliance scan, the
preview of Apply All Safe Fixes and a restore from the backup browser.

> **PySide6** needs a working Qt platform plugin (xcb on X11/Wayland).

## 🛠️ Troubleshooting

**GUI cannot connect to the daemon:** the daemon is not running. It is
installed and started by `harden` (issue #108). Manual start (root):

```bash
cd /usr/local/lib/linux-setup && sudo venv/bin/python -m backend.linux_setupd
```

The daemon is the module `backend.linux_setupd` of the installed tree, started there as the
unit `linux-setupd.service` does (`WorkingDirectory=/usr/local/lib/linux-setup`).

Check: `systemctl status linux-setupd.service`.

**After updating linux-setup**, restart the daemon so new D-Bus methods
and code are live (a stale daemon answers UnknownMethod for new buttons):

```bash
sudo systemctl restart linux-setupd.service
```

`harden` does this automatically since issue #120.

**Every button that reads ends with `AccessDenied` and "polkit unavailable:
org.freedesktop.PolicyKit1.Error.Failed":** the daemon asks for
`org.astrapi.linux-setup.read`, and the installed polkit policy is an
earlier one that declares only `org.astrapi.linux-setup.manage` (polkit
answers a check for an action it does not know with an error, and the daemon
refuses the call). `harden` installs the policy before the daemon's code, so
a harden run leaves no such pair behind; if a tree was copied by other
means, run `sudo bash scripts/provision-security.sh harden` from the
checkout. polkit reads a changed policy file without a restart.

**"aide not found" / "oscap not found" error cards:** install the tools
once with `sudo bash scripts/install-aide.sh` / `install-openscap.sh`.

**Report opens empty / permission denied:** fixed in issue #130 — the
report file is owned by the invoking user; re-run harden or audit once
to regenerate it with correct ownership.

---

🧭 **Navigation:** ⬅️ [Previous: Rollback & Recovery](Rollback-&-Recovery.md) · 🏠 [Home](Home.md) · ➡️ [Next: Development](Development.md)
