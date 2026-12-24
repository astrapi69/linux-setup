# 🔄 Rollback & Recovery — Undo or Restore Changes

Before it changes one of the config files listed below, `provision-security.sh`
(or, for their files, `install-aide.sh` and `install-falco.sh`) copies the previous file to
`/var/backups/linux-setup/<name>_<timestamp>` (root-owned, mode 0700)
via the `backup_config` helper.

## What is backed up

Before `harden`, the SSH fix, `install-aide.sh` or `install-falco.sh`
overwrites it, a copy is made of:

| File | Changed by |
|---|---|
| `/etc/ssh/sshd_config` | the SSH fix |
| `/etc/ssh/sshd_config.d/00-linux-setup.conf` | the SSH baseline |
| `/etc/sysctl.d/99-linux-setup.conf` | the sysctl baseline |
| `/etc/ufw/sysctl.conf` | aligning UFW's sysctl file with the sysctl baseline (only when a value differs) |
| `/etc/aide/aide.conf` | `install-aide.sh` |
| `/etc/fail2ban/jail.d/linux-setup.local` | the Fail2ban jail |
| `/etc/audit/rules.d/linux-setup.rules` | the audit rules |
| `/etc/apt/apt.conf.d/20auto-upgrades` | the automatic updates step |
| `/etc/ufw/sysctl.conf` | setting the values of the sysctl baseline in UFW's own sysctl file |
| `/etc/ufw/ufw.conf`, `/etc/default/ufw`, `/etc/ufw/user.rules`, `/etc/ufw/user6.rules` | enabling UFW, its default policies and its rules (only the files UFW really changed) |
| `/etc/falco/falco_rules.local.yaml` | `install-falco.sh` |
| `/etc/aide/aide.conf` | `install-aide.sh` |
| `/etc/systemd/system/linux-setup-audit.timer`, `/etc/systemd/system/linux-setup-audit.service`, `/usr/bin/linux-setup-backend`, `/usr/bin/linux-setupd` | `harden`, which removes the units and launchers of an earlier layout (see Scheduling & Automation); a restore only puts the file back, it does not enable or start a unit, and the next `audit` reports the file again |

The automatic updates file, the UFW files, UFW's sysctl file, the Falco
rules and `aide.conf` get no backup when the step leaves their content as
it is. The SSH baseline, the sysctl baseline, the Fail2ban jail and the
audit rules are backed up on every `harden` run that finds them, so each
run adds one copy, also when the content stays the same.

This table is the list `BACKED_UP_FILES` in `scripts/common.sh`: the files
a restore writes. A backup is named after its file:
`<file name>_<YYYY-MM-DD>_<HHMMSS>`, for example
`sshd_config_2026-01-01_070000` for `/etc/ssh/sshd_config`.

## What is not backed up

A file that did not exist before has no backup, because there is no earlier
state to keep. On a system where `harden` runs for the first time, the
drop-ins it creates (the sysctl baseline, the Fail2ban jail, the audit
rules, the SSH baseline) therefore cannot be "restored" away: to undo them,
delete the file yourself. Only a second `harden` run, or a change you make
yourself, leaves a backup of them.

Written without a backup:

- by `harden`: `/etc/default/linux-setup`, the units `security-check.service`,
  `security-check.timer` and `linux-setupd.service` in `/etc/systemd/system/`,
  the timer override `security-check.timer.d/override.conf`, the polkit
  policy, the D-Bus configuration, `/etc/logrotate.d/linux-setup` and the
  `CHKROOTKIT_MAIL_TO` line in `/etc/linux-setup/security.env`; it also deletes
  `/etc/audit/rules.d/99-linux-setup.rules`, the name an older
  `install-auditd.sh` gave the same rules;
- by `install-falco.sh`, when the Falco package is not installed yet: Falco's
  apt source list and keyring;
- by `install-aide.sh`: the `aide-check` service and timer;
- by `install-auditd.sh`: the audit rules `/etc/audit/rules.d/linux-setup.rules`;
- by `install-firewall.sh`: the UFW files it changes (an earlier version
  also copied the Fail2ban jail, see below);
- by `install-security-timer.sh`: the `security-check` service and timer,
  `/etc/logrotate.d/linux-setup` and `/etc/default/linux-setup`; it also
  replaces `/etc/linux-setup/security.env` with the repository's copy;
- by the firewall fix (`firewall.disabled`): the UFW files it changes when it
  adds the SSH rule and enables UFW;
- by a change of a System setting in the GUI: `20auto-upgrades`, the timer
  override and `security.env`.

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

Backups are created **automatically** by `harden`, the SSH fix,
`install-aide.sh` and `install-falco.sh` before they change one of the
files in the first table (issue #70);
you do not need to create them yourself.
In the GUI, the Backups browser shows the full path, lets you inspect
the backup content ("Show Details" in the restore confirmation) and
restores with consent.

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
rollback restore BACKUP TARGET` and the GUI take the same arguments. Any
other backup or target (a path as the backup, a file not in the table, the
backup of another file, a target that is a link) is refused: nothing is
copied, one line on stderr says why, and the command exits with 2.

Restoring an `sshd_config` validates with `sshd -t` first: on failure the
previous state is kept and the command exits non-zero; on success the SSH
service is reloaded.

A restore also applies the file it copied back, chosen by the target path:

| Target | Applied with |
|---|---|
| `/etc/sysctl.d/99-linux-setup.conf` | `sysctl --system` |
| `/etc/fail2ban/jail.d/linux-setup.local` | `fail2ban-client reload` |
| `/etc/audit/rules.d/linux-setup.rules` | `augenrules --load` |
| `/etc/ssh/sshd_config` | `sshd -t`, then the SSH service is reloaded |

The command prints a line `Applied: ...` when it ran. If it fails, the
restore exits non-zero and says so on stderr; the restored file stays in
place, it is what you asked for, but it is not in effect yet. Fix the cause
and run the command from the table by hand. Any other file of the list is
only copied back.

➡️ Verify integrity after a restore:

```bash
bash scripts/verify-security-json.sh
```

---

🧭 **Navigation:** ⬅️ [Previous: Audit & Reporting](Audit-&-Reporting.md) · 🏠 [Home](Home.md) · ➡️ [Next: GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md)
