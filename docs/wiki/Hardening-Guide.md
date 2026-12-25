# 🛡️ Hardening Guide — Baseline Protections

What `sudo bash scripts/provision-security.sh harden [--profile desktop|server|minimal]`
installs and configures (idempotent, apt-based; the config files listed in
[Rollback & Recovery](Rollback-&-Recovery.md) are backed up before they change):

A repeated harden skips the setup steps whose effect is still fresh and
runs no scanner; see [What harden skips, and what always runs fresh](#what-harden-skips-and-what-always-runs-fresh).

## 🔥 Firewall (UFW)
- Default: deny incoming; OpenSSH allowed **before** enabling (no lockout)
- The rule is for the ports the SSH server listens on, read from its effective configuration (`sshd -T`, or `sshd -G` where `sshd -T` prints nothing); port 22 when that configuration names none. When sshd prints no configuration at all, the ports are unknown: no port is guessed, UFW is left as it is and the run records `firewall.ssh_rule_missing`. The firewall fix (`firewall.disabled`) then does not enable UFW either.
- Outgoing per profile: `desktop`/`minimal` allow; `server` **deny** + allowlist (DNS, HTTP/HTTPS, NTP)
- Logs: `/var/log/ufw.log`
- A repeated harden leaves an active UFW as it is: `ufw --force enable` runs only when UFW is not active or does not start at boot, and `ufw default` only for a direction whose policy `ufw status verbose` does not report. Both commands make ufw write its rules files again (see the table below)

## 🧱 Fail2ban
- Jail: `/etc/fail2ban/jail.d/linux-setup.local` (from `security/config/fail2ban/jail.local`)
- Takes effect at once: a Fail2ban that is not running reads the jail when harden starts it; a running one is reloaded (`systemctl reload fail2ban`, which runs `fail2ban-client reload`) when the run changed the jail, and not otherwise. A failed reload is the finding `fail2ban.jail_not_reloaded`; the jail then takes effect when Fail2ban restarts
- Ban policy: default bantime 1h / maxretry 5; sshd jail bantime 24h / maxretry 3

## 🔍 Auditd
- Rules: `security/config/audit.rules` → `/etc/audit/rules.d/linux-setup.rules`
- Report: `aureport --summary`

## 🧮 Kernel / sysctl baseline (dev-sec os-hardening)
- `security/config/sysctl-hardening.conf` → `/etc/sysctl.d/99-linux-setup.conf`, applied with `sysctl --system`
- A failed `sysctl --system` (sysctl could not write a value it read, for example on a read-only `/proc/sys`; an unknown key does not count) is a warning and the finding `sysctl.baseline_not_applied`, once per run, and the run goes on; the file stays installed, and `sudo sysctl --system` shows which value it cannot set
- dmesg/kptr restrict, ASLR, ptrace scope, rp_filter, redirects, syncookies, protected links, …
- UFW reads its own `/etc/ufw/sysctl.conf` when it starts and that file overrides `/etc/sysctl.d`, so harden first sets the values the baseline names in it (for example `log_martians`, which UFW ships as 0), after a backup, and applies the baseline again after the firewall step. Other lines of that file are left as they are.

## 🔑 SSH baseline (dev-sec ssh-hardening)
- **Requires openssh-server.** If it is absent, the SSH checks are
  skipped and the drop-in is not applied: harden leaves SSH as it is and
  records `ssh.baseline_not_applied` as an info finding with status ok,
  since there is no SSH login to change. Install it first with the
  existing installer: `bash scripts/install-openssh-server.sh`, then run
  harden again.
- Drop-in: `security/config/ssh/00-linux-setup.conf` → `/etc/ssh/sshd_config.d/00-linux-setup.conf`
- PermitRootLogin no, PasswordAuthentication no, MaxAuthTries 3, modern Ciphers/MACs/Kex
- Validated with `sshd -t` before it is installed and again with it, before the reload. When `sshd -t` refuses the configuration as it is, harden leaves SSH as it is; when it refuses the configuration with the drop-in, harden puts back the drop-in that was there before (or removes the new one) and does not reload sshd. Either way `ssh.baseline_not_applied` (high, unfixed) says which of the two `sshd -t` refused; `sudo sshd -t` shows why.
- Reloaded through the SSH unit the host has: `ssh.service` on Debian and Ubuntu, `sshd.service` on Fedora, Arch and others, whichever runs (`systemctl reload`, which makes sshd reread its configuration; open sessions keep running). Where neither runs, for example on Ubuntu with socket activation before the first connection, nothing is reloaded: sshd reads the drop-in when it starts. harden never starts, stops or restarts sshd. A reload that fails is a warning and the finding `ssh.baseline_not_reloaded` (high), and the run goes on; reload the unit by hand once the cause is fixed (`sudo systemctl reload ssh.service`, or `sshd.service`).
- Password login and root login over SSH end with it (`PermitRootLogin no` keeps root out with a key too, sshd_config(5)). So harden applies it only where `scripts/check-ssh-key-login.sh` confirms key login over SSH for the invoking user: the user behind `sudo`, or the caller of the GUI. It asks the check before the run changes anything and again just before the SSH step, and applies the drop-in only when both answers are yes. Otherwise this run does not touch SSH (no drop-in written or removed, no reload of sshd), the run goes on, and the finding `ssh.baseline_not_applied` (high, unfixed, no automatic fix) names the user, the reason and what to do. A harden run as root without `sudo` checks root, which the baseline keeps out, so it leaves SSH as it is and says to run harden through `sudo` as the user who logs in with a key. The baseline is applied whole or not at all.
- A drop-in that an earlier run installed stays in place and in force when the check now does not say yes: harden neither removes nor rewrites it, and the finding and the preview say so.
- harden gives the check 60 seconds; when it has not answered by then, the answer is "cannot tell" and none of its processes is left running.
- The separate fix for `ssh.password_auth_enabled` (*Apply Fix* and *Apply All Fixes* in the dashboard, `linux-setup fix ssh.password_auth_enabled`, `scripts/provision-security.sh fix --fix ssh.password_auth_enabled`) asks this check first, for the same user, and switches password login off in `sshd_config` on yes. Without a yes it changes nothing and is reported as not applied, with the check's answer and how to apply it deliberately. Only `sudo linux-setup fix ssh.password_auth_enabled` on a terminal can apply it all the same: it shows the check's answer and that password login over SSH is then switched off although no working key login was found, so that a machine reached only over SSH can no longer be entered, and applies the fix only when you agree and the check, asked again, gives the same answer. `--yes` and *Apply All Fixes* never agree for you.
- What counts as key login (OpenSSH 10.2, sshd(8) and sshd_config(5)). The check does not reproduce sshd: it says yes only in the plain case below and "cannot tell" for everything it does not evaluate. "no" says that it found no way in for the user (no account, root, no home, a shell that refuses, `PubkeyAuthentication no`, a list that leaves the user out, or no key that counts); sshd may still let a key in there in a few cases, such as a missing home with an absolute AuthorizedKeysFile or a user without a shell who only forwards ports. harden leaves SSH as it is on "no" and on "cannot tell" alike.
  - The account exists, is not root, and has a home and a login shell that sshd accepts (not `nologin` or `false`).
  - `sudo sshd -T -C user=<name>` reports `PubkeyAuthentication yes` (no: "no"), AuthenticationMethods `any` or with one list that is `publickey` alone, `UsePAM yes`, `PermitTTY yes`, no ForceCommand, no ChrootDirectory, no RevokedKeys and a PubkeyAcceptedAlgorithms that is a plain list of names (not starting with `+`, `-` or `^`, without `*`, `?` or `!`); `RefuseConnection yes` is "no". Anything else is "cannot tell".
  - `sshd_config` and the files its Include lines name hold Match blocks only on User, Group or All. `sshd -T -C user=` leaves out blocks on Address, LocalAddress, LocalPort, Host and RDomain, so such a block, a Match, Include or AuthorizedKeysFile line with quotes or a backslash (sshd resolves them, and `sshd -T` prints an AuthorizedKeysFile entry with a space as two), or an Include the check cannot read is "cannot tell". The check passes the same `sshd_config` to `sshd -T` with `-f`.
  - The SSH service starts sshd without options of its own: `systemctl show ssh.service` (else `sshd.service`) gives an ExecStart of sshd with nothing but `-D` and `$SSHD_OPTS`, and SSHD_OPTS is empty in the unit's Environment and in its EnvironmentFile (`/etc/default/ssh` on Debian and Ubuntu). Options there apply on top of `sshd_config` and `sshd -T` does not see them, so anything else, or a machine where systemd has neither unit, turns a yes into "cannot tell".
  - Plain names in AllowUsers, DenyUsers, AllowGroups and DenyGroups let the user in; patterns and `USER@HOST` entries are "cannot tell" unless a plain name already refuses.
  - A file of AuthorizedKeysFile (with its `%h`, `%u`, `%U` and `%%` tokens) holds a plain key line: the type is one of `ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`, `sk-ssh-ed25519@openssh.com` and `sk-ecdsa-sha2-nistp256@openssh.com`, the next field is a key that `ssh-keygen -l` reads as that type, PubkeyAcceptedAlgorithms accepts it, an RSA key has at least RequiredRSASize bits, and a security key (`sk-`) counts only while PubkeyAuthOptions is none. A certificate line never counts, nor does a line that starts with another blank than a space or a tab or whose options end in a comma (sshd refuses both). Options count only when they are `no-agent-forwarding`, `no-port-forwarding`, `no-X11-forwarding`, `no-user-rc`, `agent-forwarding`, `port-forwarding`, `X11-forwarding`, `user-rc`, `pty` or `no-touch-required`; `command=`, `from=`, `restrict`, `no-pty`, `expiry-time=`, `verify-required` and every other option make the line not count. sshd uses the first line that holds the offered key, in the files in their order, so a key that an earlier line already holds with options does not count either: without another key that counts, the answer is "cannot tell".
  - The key files are read with the user's ids, as sshd reads them: a file counts only when it is a regular file the user can read and, with StrictModes, the file and the directories above it up to the home belong to the user or root and are not writable by group or others. The check reads at most 262144 bytes and 2000 lines of a file, within 20 seconds; a larger file or a longer read is "cannot tell".
  - A key counts only from a file that sshd can read at the next login as well. sshd reads the key file before the session of the login starts, so a home that is unlocked or mounted at login, or a network file system, can hide the file at the next login, after password login is off. The check answers "cannot tell" for a key file whose path runs over a file system that `stat -f` names ecryptfs, fuseblk (every FUSE file system), nfs, cifs, smb, smb2, autofs, afs, k-afs, coda, ceph or v9fs, or a type it does not know; over a mount point at or below the home (pam_mount, systemd-homed); in a home with `/home/.ecryptfs/USER` or `~/.ecryptfs` (eCryptfs) or with `/home/USER.home` or `/home/USER.homedir` next to it (systemd-homed); and on a file system with `.fscrypt` at its root (fscrypt with pam_fscrypt). It does not see a home encrypted or mounted by other means. A key in another file that is not affected still counts.
  - AuthorizedKeysCommand, TrustedUserCAKeys and an AuthorizedKeysFile entry with a wildcard or another token are not evaluated: without a key in a file they make the answer "cannot tell".
  - Not checked, because they refuse password login as well: account and password expiry and PAM account rules.
- What the check cannot see: your client's side (that you hold the private key and your client offers it), the drop-in's own `MaxAuthTries 3` and Ciphers, MACs and KexAlgorithms (a client whose agent offers several other keys first, or that knows none of the listed algorithms, is refused once the baseline is in force), and every account other than the invoking user.
- The drop-in keeps `MaxAuthTries 3` on purpose. The preview's note on the drop-in and the log of harden say the same as this: The drop-in also allows 3 authentication attempts per connection (MaxAuthTries 3), and the Fail2ban jail of linux-setup bans an address for 24 hours after 3 failed logins within 10 minutes: a client that offers several other keys first can be cut off and banned. Before you close the session you work in, log in again with your key in a second session; reloading sshd leaves open sessions running.
- Check it by hand: `sudo bash scripts/check-ssh-key-login.sh [USER]` prints one line, `yes: ...`, `no: ...` or `cannot tell: ...` with the reason, and exits 0 for yes, 1 otherwise and 2 for a usage error. Without USER it checks the invoking user.
- The preview (`plan`) says it in a note on the drop-in's entry. As root (the GUI's preview through the daemon, `sudo linux-setup plan`) it runs the check: the entry shows the drop-in with what the check found, or the action `unchanged` with the reason and what to do. Without root it cannot run the check (`sshd -T` needs root) and says that harden decides. In the GUI an answer that changes between the preview and the run ends in a new preview: the daemon binds the consent to the plan.
- `sshd -t` and `sshd -T` accept the configuration only when the directory `/run/sshd` exists, which the SSH service creates when it starts; on a machine where the service has not run yet they fail with `Missing privilege separation directory: /run/sshd`. So harden, the fixes `ssh.password_auth_enabled` and `firewall.disabled`, and a restore of an SSH file (`rollback.sh`) create it first when it is missing (owner root, mode 0755, as the service does) and never remove it. `/run` is emptied at every boot, so it lasts until the next reboot. harden creates it in the SSH step, after the first answer of the key login check: that answer is asked before the run changes anything, as the preview asked it, so where the directory is missing the check's `sshd -T` fails and the answer is "cannot tell". The next harden run, with the directory there, can say yes.
- The check reads the effective configuration with `sshd -T`, and with `sshd -G` where `sshd -T` prints nothing (`sshd -G` needs neither `/run/sshd` nor the host keys; OpenSSH 9.3 and later have it, Ubuntu 22.04's 8.9 does not). When neither prints a configuration, the check reports `ssh.config_unreadable` (high) with the first line `sshd -T` wrote, and the SSH baseline is not checked. It has no automatic fix: run `sudo sshd -t` to see the reason. When it is the missing `/run/sshd`, the check can read the configuration after the SSH service has started once, or after a harden run.
- Keyboard-interactive login is a second way to log in with a password: with `UsePAM yes`, sshd asks PAM, and PAM usually asks for the account's password, even with `PasswordAuthentication no` (sshd_config(5) says to disable one of the two). The drop-in leaves `KbdInteractiveAuthentication` as it is. When `sshd -T` shows `kbdinteractiveauthentication yes` together with `usepam yes`, the check reports `ssh.kbd_interactive_with_pam` (medium). It has no automatic fix: set `KbdInteractiveAuthentication no` where sshd reads it first (the files in `/etc/ssh/sshd_config.d/` come before `/etc/ssh/sshd_config` on Debian and Ubuntu, and sshd takes the first value it reads), run `sudo sshd -t`, reload the SSH unit (the finding names the command for the host's unit, `sudo systemctl reload ssh.service` or `sudo systemctl reload sshd.service`) and confirm with `sudo sshd -T`. Ubuntu's shipped `/etc/ssh/sshd_config` sets it to no.

## 📦 Automatic security updates
- `unattended-upgrades` + `apt-listchanges` installed and enabled via `/etc/apt/apt.conf.d/20auto-upgrades`

## 🛡️ AppArmor
- `apparmor` + `apparmor-utils` installed, service enabled; verify flags disabled/complain-mode

## 🦅 Falco Runtime Security (desktop/server profiles)
- Installed via `install-falco.sh` (official repo / AUR), unit auto-selected (prefers `falco-modern-bpf`)
- Local rules: `security/config/falco_rules_local.yaml` → `/etc/falco/falco_rules.local.yaml`
- Takes effect at once: a Falco that is not running reads the rules when harden starts the selected unit; a running one is restarted when the run installed the package or changed the rules, and left alone otherwise. Another driver unit that runs is stopped, since the driver units are alternatives

## 📁 AIDE file integrity (desktop/server profiles)
- Tuned `security/config/aide.conf` → `/etc/aide/aide.conf`
- Baseline: harden takes it at its very end, after the last step that writes below the watched trees (`/etc`, `/usr`, ...), so a fresh harden is not reported against itself
- A later harden renews the baseline at its end only when its own run changed something AIDE watches: a file or directory below the trees of the installed `aide.conf` (searched with `find -cnewer` against the start of the run), or a package (`/var/lib/dpkg/status` changed during the run). A search that fails counts as a change, and so does the SSH baseline drop-in, whose owner and mode harden sets again on every run that installs it (see below). Otherwise the baseline stays as it is, the run says so in its output and with the finding `aide.baseline_kept` (info), and a change made outside harden stays for the next check to report
- When it renews, it first records what the check says against the old baseline (the findings of `check-aide.sh`) in `/var/lib/linux-setup/reports/aide_pre_renew_report.json`, so a renewal never swallows a change unseen; look at that file before you trust the new baseline. When the check found changes, the harden run lists them among its findings as `aide.baseline_renewed`, with the numbers of added, removed and changed entries
- Accept changes outside harden (for example after package updates you have looked at): `sudo bash scripts/install-aide.sh --renew`. It always renews: it runs `aide --update` (aide(1): checks the database and writes a new one; the new database goes to `aide.db.new`), records the report as above, moves `aide.db.new` over `/var/lib/aide/aide.db` and clears the last check report. Without a baseline it takes one. It is not run automatically on package updates
- A renewal and an AIDE check run as root exclude each other through the lock `/run/linux-setup-aide.lock` (`flock`, util-linux): a renewal waits for a running check, at most an hour; a check that finds a renewal running does not run and says so (exit 4), and the last report stays
- Weekly check: `aide-check.timer` (Sun 04:00) runs the root-owned `check-aide.sh`

## 🧪 Malware / audit tooling
- `chkrootkit`, `rkhunter` (signatures updated where the distribution allows it; file properties updated when packages changed), `lynis`
- harden installs them; their scans run in `audit`, not in harden (see below)
- Daily verification via the canonical `security-check.timer` (07:00)

## What harden skips, and what always runs fresh

A repeated harden should be fast, but a security check must never show an
old result: a cached result would give a false sense of security (issue
#151). So harden skips a setup step only when its effect is already there,
and it never reuses the result of a check.

Setup steps that run only when needed:

| Step | Runs only when | Limit and seams |
|------|----------------|-----------------|
| `apt update` (harden, and `apt-get update` in the AIDE installer) | the package lists are 6 hours old or older, or there are none. Their age is that of `/var/lib/apt/periodic/update-success-stamp`, which apt touches after every successful update (the hook `APT::Update::Post-Invoke-Success` in `/etc/apt/apt.conf.d/15update-stamp`, package `update-notifier-common`); without that file, that of the newest list in `/var/lib/apt/lists`. When the install fails after a skipped update, harden and the AIDE installer update once and install again; a second failure ends the run | `LS_APT_LISTS_MAX_AGE` (seconds, default 21600; 0 updates every time), `LS_APT_UPDATE_STAMP`, `LS_APT_LISTS_DIR` |
| `rkhunter --propupd` | `/var/lib/dpkg/status`, which dpkg rewrites when a package changes, is newer than rkhunter's property database `/var/lib/rkhunter/db/rkhunter.dat`, or that database is missing or empty | `LS_RKHUNTER_DAT`, `LS_DPKG_STATUS` |
| Falco package (`install-falco.sh`) | the `falco` package is not installed | |
| Falco restart (`install-falco.sh`) | Falco runs, and the run installed the package or changed its local rules; a selected unit that does not run is started instead | |
| `ufw --force enable` | UFW is not active (`ufw status`), or it does not start at boot (`ENABLED` in `/etc/ufw/ufw.conf` is not `yes`). ufw writes `user.rules` and `user6.rules` again whenever it starts the firewall | `LS_UFW_CONF` |
| `ufw default <policy> <direction>` | UFW is not active, or `ufw status verbose` reports another default policy for that direction. ufw writes `/etc/default/ufw`, `after.rules` and `after6.rules` again on every call | |
| Installing a file: config files, drop-ins, units, the timer scripts and the code trees below `/usr/local/lib/linux-setup/` | the file is missing, or its content, owner or mode differs from what harden installs | |
| Writing a System setting that is set: the weekly schedule into the timer override, the mail recipient into `/etc/linux-setup/security.env` | the file is missing, or it holds something other than what the setting writes (for `security.env`: the file with the `CHKROOTKIT_MAIL_TO` line set) | `LS_SETTINGS_FILE`, `LS_SECURITY_ENV` |
| The daemon's venv, and `pip install dbus-next` | the venv is missing; `dbus_next` cannot be imported from it | |
| Renewal of the AIDE baseline at the end (desktop and server profiles) | there is no baseline yet; or this run changed a package, or a file or directory below the trees `aide.conf` watches; or the search for such a change failed | `LS_AIDE_WATCHED_TREES` (paths separated by spaces), `LS_AIDE_DB`, `LS_AIDE_CONF`, `LS_DPKG_STATUS`, `LS_AIDE_LOCK`, `LS_AIDE_LOCK_WAIT` (seconds, default 3600) |

A harden run says in its output whether `apt update`,
`rkhunter --propupd` and the renewal of the AIDE baseline ran or were
skipped, and why. `rkhunter --propupd` and the renewal take every file as
it is as genuine, so running them less often also accepts fewer changes
unseen.

A file that is already as harden installs it is not written again, nor are
its owner and mode set again, so it keeps its inode and its times and a
harden that has nothing to change leaves nothing for `find -cnewer` or AIDE
to see; the SSH baseline drop-in is the exception, installed with
`install -C`, which leaves its content but sets owner and mode again.

Still on every harden: `apt install` (it changes nothing for packages that
are installed), the comparison of each file and of each System setting
that is set with what harden writes, `sysctl --system` and the restart of
the daemon.

Not run by harden: the scanners. Lynis and chkrootkit run in `audit`
(`sudo bash scripts/provision-security.sh audit`, or `linux-setup audit`);
a quick audit (`--quick`, the GUI's Run Quick Audit) leaves chkrootkit out, the GUI's Run Full Audit runs it.
A harden run says so in its output and with the finding
`scan.not_run_in_harden` (severity info): before, its findings held Lynis'
warnings, and a shorter list is no improvement.

Always fresh, never cached:

- At the end of every harden and every audit: the firewall state (`ufw status`), the baseline check (`verify-security-json.sh`) and the process check (`verify-processes.sh`).
- In every audit: Lynis, and chkrootkit unless the audit is quick.
- Whenever they are started (weekly timer, GUI button, script): the AIDE check (`check-aide.sh`) and the compliance scan (`compliance-scan.sh`). The baseline check shows the findings of their last run. An AIDE check started while harden renews the baseline does not run, and says so.

## 🗂️ Profiles
See [Configuration & Profiles](Configuration-&-Profiles.md). `minimal` skips Falco/AIDE.

## 🔌 D-Bus daemon deployment
harden also deploys the GUI backend stack (issue #108):
- polkit policy → `/usr/share/polkit-1/actions/org.astrapi.linux-setup.policy`
- D-Bus conf → `/etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf`
- backend (root-owned) → `/usr/local/lib/linux-setup/backend/` + venv with `dbus-next`
  in the one version `packaging/daemon-requirements.txt` names (0.2.3), installed
  with `pip install --require-hashes --no-deps`, so pip takes only the wheel or
  sdist whose sha256 the file lists; a venv that already holds that version
  gets no install call
- a harden started in a checkout installs `backend/` (its python files and
  interface XML), `gui/`, `scripts/`, `security/` and `packaging/` below
  `/usr/local/lib/linux-setup/` as the checkout has them, root-owned,
  without python's byte-code caches; directories and the scripts (`*.sh`)
  get mode 0755, `common.sh`, which the scripts source, and every other file
  0644. A file the checkout no longer has (renamed or removed by an update,
  or added there by hand) is removed from the installed tree, so the daemon
  never runs beside a module of an earlier layout; a file that is already
  as the checkout has it is not written again. A harden started from the
  installed tree installs none of these trees and removes nothing there
- `linux-setupd.service` (canonical unit in `security/systemd/`) installed and enabled;
  it sets `PYTHONDONTWRITEBYTECODE=1`, so the daemon writes no byte-code
  caches into the installed tree

➡️ **See also:** [🔍 Audit & Reporting](Audit-&-Reporting.md)

---

🧭 **Navigation:** ⬅️ [Previous: Security Verification](Security-Verification.md) · 🏠 [Home](Home.md) · ➡️ [Next: Supported Distributions](Supported-Distributions.md)
