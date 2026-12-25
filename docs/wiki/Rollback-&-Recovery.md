# 🔄 Rollback & Recovery — Undo or Restore Changes

Before it changes one of the config files listed below, `provision-security.sh`
(or, for their files, `install-aide.sh`, `install-auditd.sh`, `install-falco.sh`,
`install-firewall.sh`, `install-ufw.sh` and the daemon when a System setting
changes) copies the previous file to
`/var/backups/linux-setup/<name>_<timestamp>` (root-owned, mode 0700)
via the `backup_config` helper. A backup that exists is never overwritten.

## What is backed up

Before `harden`, the SSH fix, the firewall fix, `install-aide.sh`,
`install-auditd.sh`, `install-falco.sh`, `install-firewall.sh`,
`install-ufw.sh` or a change of a System setting in the GUI overwrites or
removes it, a copy is made of:

| File | Changed by |
|---|---|
| `/etc/ssh/sshd_config` | the SSH fix |
| `/etc/ssh/sshd_config.d/00-linux-setup.conf` | the SSH baseline |
| `/etc/sysctl.d/99-linux-setup.conf` | the sysctl baseline |
| `/etc/ufw/sysctl.conf` | aligning UFW's sysctl file with the sysctl baseline (only when a value differs) |
| `/etc/aide/aide.conf` | `install-aide.sh` |
| `/etc/fail2ban/jail.d/linux-setup.local` | the Fail2ban jail |
| `/etc/audit/rules.d/linux-setup.rules` | the audit rules, by `harden` and by `install-auditd.sh` |
| `/etc/apt/apt.conf.d/20auto-upgrades` | the automatic updates step, and a change of the System setting Automatic security updates |
| `/etc/linux-setup/security.env` | the mail recipient (`CHKROOTKIT_MAIL_TO`), by `harden` and by a change of the System setting Mail recipient |
| `/etc/systemd/system/security-check.timer.d/override.conf` | the timer schedule of `security-check.timer`, by `harden` and by a change of the System setting Timer schedule: both write it for the weekly schedule and remove it for the daily one (`harden` only when it holds what the weekly schedule writes); its backups are named `override.conf_...` |
| `/etc/ufw/ufw.conf`, `/etc/default/ufw`, `/etc/ufw/user.rules`, `/etc/ufw/user6.rules` | enabling UFW, its default policies and its rules, by `harden`, by the firewall fix (`firewall.disabled`), by `install-firewall.sh` and by `install-ufw.sh` with `UFW_ENABLE=true` (only the files UFW really changed) |
| `/etc/falco/falco_rules.local.yaml` | `install-falco.sh` |
| `/etc/systemd/system/linux-setup-audit.timer`, `/etc/systemd/system/linux-setup-audit.service`, `/usr/bin/linux-setup-backend`, `/usr/bin/linux-setupd` | `harden`, which removes the units and launchers of an earlier layout (see Scheduling & Automation); a restore only puts the file back, it does not enable or start a unit, and the next `audit` reports the file again |

A file gets no backup when the step leaves its content as it is, so a
repeated run adds no copy of content that is already in place. Three
exceptions: the SSH fix backs up `/etc/ssh/sshd_config` every time it runs,
`harden` backs up each file of an earlier layout before it removes it, and
the daily Timer schedule, in `harden` and in a change of the setting, backs
up the override before it removes it.

This table is the list `BACKED_UP_FILES` in `scripts/common.sh`: the files
a restore writes. A backup is named after its file:
`<file name>_<YYYY-MM-DD>_<HHMMSS>`, for example
`sshd_config_2026-01-01_070000` for `/etc/ssh/sshd_config`. A second backup
of the same file in the same second, from the same run or from one that runs
at the same time, gets `.1` after the time, a third `.2`, and so on:
`sshd_config_2026-01-01_070000.1`. The name binds the backup to its file:
a restore takes it onto that file only.

## What is not backed up

A file that did not exist before has no backup, because there is no earlier
state to keep. On a system where `harden` runs for the first time, the
drop-ins it creates (the sysctl baseline, the Fail2ban jail, the audit
rules, the SSH baseline) therefore cannot be "restored" away: to undo them,
delete the file yourself. A later `harden` run backs one of them up only
when it changes its content, for example after you edited the file.

Written without a backup:

- by `harden`: `/etc/default/linux-setup`, the units `security-check.service`,
  `security-check.timer` and `linux-setupd.service` in `/etc/systemd/system/`,
  the polkit policy, the D-Bus configuration and
  `/etc/logrotate.d/linux-setup`; it also deletes
  `/etc/audit/rules.d/99-linux-setup.rules`, the name an older
  `install-auditd.sh` gave the same rules. Started in a checkout, it installs
  the code the daemon and the timers run below `/usr/local/lib/linux-setup/`
  without a backup, and deletes from its `backend/`, `gui/`, `scripts/`,
  `security/` and `packaging/` what the checkout no longer has, a file you
  added there included (see the Hardening Guide);
- by `install-falco.sh`, when the Falco package is not installed yet: Falco's
  apt source list and keyring;
- by `install-aide.sh`: the `aide-check` service and timer;
- by `install-security-timer.sh`: the `security-check` service and timer,
  `/etc/logrotate.d/linux-setup` and `/etc/default/linux-setup`, in which it
  keeps the profile a `harden` run recorded (`LS_PROFILE`); it installs the
  repository's copy of `/etc/linux-setup/security.env` only where there is
  none, and leaves one that is there as it is;
- by a change of a System setting in the GUI: `/etc/linux-setup/settings.json`,
  where the settings are stored.

### A second Fail2ban jail file from an earlier version

An earlier `install-firewall.sh`, which `make install-stack` and the TUI's
install entry ran before they ran `harden`, copied the jail template
`security/config/fail2ban/jail.local` to `/etc/fail2ban/jail.d/jail.local`
as well, beside harden's `/etc/fail2ban/jail.d/linux-setup.local`. It
installs no jail file now, and nothing removes the one it left: the name is
not one only linux-setup uses, and the file may hold settings of your own.
It does not change what `harden` set: Fail2ban reads the `jail.d/*.local`
files in alphabetical order, and a setting read later wins (jail.conf(5)).
`linux-setup.local` is read after `jail.local` and sets every key the
template sets, which only ever changed in its comments. When the file holds
nothing of your own, remove it and restart Fail2ban:

```bash
sudo rm /etc/fail2ban/jail.d/jail.local
sudo systemctl restart fail2ban
```

## List backups

Backups are created **automatically** by `harden`, the SSH fix, the
firewall fix, `install-aide.sh`, `install-auditd.sh`, `install-falco.sh`
and a change of a System setting before they change one of the files in
the first table (issue #70);
you do not need to create them yourself.
In the GUI, the Backups browser shows the full path, lets you inspect
the backup content ("Show Details" in the restore confirmation) and
restores with consent. In the TUI, `rollback` lists the backups and
`restore` offers each backup of the list with the file it goes back to,
asks, and restores it; both run `rollback.sh` as root through sudo, since
the backup directory is root's alone (mode 0700).

```bash
sudo bash scripts/rollback.sh --list
```

## Restore a backup

```bash
sudo bash scripts/rollback.sh --restore \
  sshd_config_2026-01-01_070000 /etc/ssh/sshd_config
```

A restore copies a backup back onto the file it was taken from, and
nothing else. Give the backup by its name as `--list` prints it (a file
directly in `/var/backups/linux-setup/`, not a link) and as the target the
file from the table above that the backup was taken of. `linux-setup
rollback restore BACKUP TARGET`, the GUI and the TUI's `restore` take the
same arguments; the TUI shows a refusal as refused. Any
other backup or target (a path as the backup, a file not in the table, the
backup of another file, a target that is a link) is refused: nothing is
copied, one line on stderr says why, and the command exits with 2.

Restoring an `sshd_config` validates with `sshd -t` first: on failure the
previous state is kept and the command exits non-zero. `sshd -t` needs the
directory `/run/sshd`, which the SSH service creates when it starts: when
it is missing, the restore creates it first (owner root, mode 0755), as
harden does, and never removes it. On success the SSH
unit the host has, `ssh.service` or `sshd.service`, is reloaded where it
runs. Where neither runs, nothing is reloaded and sshd reads the restored
file when it starts. A reload that fails makes the command exit 1 and
say so on stderr; the restored file stays in place.

A restore also applies the file it copied back, chosen by the target path:

| Target | Applied with |
|---|---|
| `/etc/sysctl.d/99-linux-setup.conf` | `sysctl --system` |
| `/etc/fail2ban/jail.d/linux-setup.local` | `fail2ban-client reload` |
| `/etc/audit/rules.d/linux-setup.rules` | `augenrules --load` |
| `/etc/ssh/sshd_config`, `/etc/ssh/sshd_config.d/00-linux-setup.conf` | `sshd -t`, then `systemctl reload` of `ssh.service` or `sshd.service`, whichever runs |
| `/etc/systemd/system/security-check.timer.d/override.conf` | `systemctl daemon-reload`, then `systemctl try-restart security-check.timer`, as a change of the Timer schedule does |

The command prints a line `Applied: ...` when it ran. If it fails, the
restore exits non-zero and says so on stderr; the restored file stays in
place, it is what you asked for, but it is not in effect yet. Fix the cause
and run the command from the table by hand. Any other file of the list is
only copied back: apt reads `20auto-upgrades` and the chkrootkit job
sources `security.env` anew at their next run.

### A restored settings file and the stored setting

A restore of `20auto-upgrades`, `security.env` or the timer override does
not change the System settings stored in `/etc/linux-setup/settings.json`:
the GUI's System tab still shows the stored value, which may now differ
from the restored file. The restored file is in effect until one of these
writes the stored value again:

| File | The next `harden` | A change of the setting |
|---|---|---|
| `20auto-upgrades` | writes it from Automatic security updates, always | writes it |
| `security.env` | writes the `CHKROOTKIT_MAIL_TO` line from Mail recipient when one is stored (empties it when the stored value is not an address); leaves the file as restored when the setting is empty; every other line stays as restored | writes the `CHKROOTKIT_MAIL_TO` line |
| timer override | writes it when Timer schedule is weekly-sun-03:00; when the schedule is daily-07:00, removes it if it holds what the weekly schedule writes and leaves any other content as restored | writes it for the weekly schedule, removes it for the daily one |

Each of these writes backs up the restored file first when it changes its
content. To keep what a restored file says, set the stored setting to the
same value. `harden` removes only the override it wrote itself; a change of
the setting removes or rewrites the file whatever it holds, after a backup.
So a restored override of your own, which no setting writes, stays while the
schedule is daily-07:00 and the setting is not changed. When either of them
writes, changes or removes the override, it runs `systemctl daemon-reload`
and `systemctl try-restart security-check.timer`.

➡️ Verify integrity after a restore:

```bash
bash scripts/verify-security-json.sh
```

---

🧭 **Navigation:** ⬅️ [Previous: Audit & Reporting](Audit-&-Reporting.md) · 🏠 [Home](Home.md) · ➡️ [Next: GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md)
