# 🛡️ Hardening Guide — Baseline Protections

What `sudo bash scripts/provision-security.sh harden [--profile desktop|server|minimal]`
installs and configures (idempotent, apt-based; the config files listed in
[Rollback & Recovery](Rollback-&-Recovery.md) are backed up before they change):

A repeated harden skips the setup steps whose effect is still fresh and
runs no scanner; see [What harden skips, and what always runs fresh](#what-harden-skips-and-what-always-runs-fresh).

## 🔥 Firewall (UFW)
- Default: deny incoming; OpenSSH allowed **before** enabling (no lockout)
- Outgoing per profile: `desktop`/`minimal` allow; `server` **deny** + allowlist (DNS, HTTP/HTTPS, NTP)
- Logs: `/var/log/ufw.log`

## 🧱 Fail2ban
- Jail: `/etc/fail2ban/jail.d/linux-setup.local` (from `security/config/fail2ban/jail.local`)
- Ban policy: default bantime 1h / maxretry 5; sshd jail bantime 24h / maxretry 3

## 🔍 Auditd
- Rules: `security/config/audit.rules` → `/etc/audit/rules.d/linux-setup.rules`
- Report: `aureport --summary`

## 🧮 Kernel / sysctl baseline (dev-sec os-hardening)
- `security/config/sysctl-hardening.conf` → `/etc/sysctl.d/99-linux-setup.conf`, applied with `sysctl --system`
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
- Validated with `sshd -t` before reload; removed again on validation failure
- Password login and root login over SSH end with it (`PermitRootLogin no` keeps root out with a key too, sshd_config(5)). So harden applies it only where key login over SSH works for the invoking user: the user behind `sudo`, or the caller of the GUI. It asks `scripts/check-ssh-key-login.sh` before the run changes anything and again just before the SSH step, and applies the drop-in only when both answers are yes. Otherwise SSH stays exactly as it is (no drop-in written or removed, no reload of sshd), the run goes on, and the finding `ssh.baseline_not_applied` (high, unfixed, no automatic fix) names the user, the reason and what to do. A harden run as root without `sudo` checks root, which the baseline keeps out, so it leaves SSH as it is and says to run harden through `sudo` as the user who logs in with a key. The baseline is applied whole or not at all.
- What counts as key login (OpenSSH 10.2, sshd(8) and sshd_config(5)): the account exists, is not root, and has a home and a login shell that sshd accepts (not `nologin` or `false`); `sudo sshd -T -C user=<name>` reports `PubkeyAuthentication yes` and AuthenticationMethods that a key alone satisfies; plain names in AllowUsers, DenyUsers, AllowGroups and DenyGroups let the user in; and a file of AuthorizedKeysFile (with its `%h`, `%u`, `%U` and `%%` tokens) that sshd accepts under StrictModes holds a key that `ssh-keygen -l` reads, of a type PubkeyAcceptedAlgorithms accepts. A key line with options counts only when they switch forwarding, `~/.ssh/rc` or a pty on or off, or are `no-touch-required`; a line with `command=`, `from=`, `restrict`, `no-pty`, `expiry-time=`, `verify-required` or any other option does not. In doubt the answer is no or cannot tell: patterns and `USER@HOST` entries in the user and group lists, ForceCommand, ChrootDirectory, AuthorizedKeysCommand and TrustedUserCAKeys are not evaluated, nor Match blocks on the client's address and the expiry of the account.
- Check it by hand: `sudo bash scripts/check-ssh-key-login.sh [USER]` prints one line, `yes: ...`, `no: ...` or `cannot tell: ...` with the reason, and exits 0 for yes, 1 otherwise and 2 for a usage error. Without USER it checks the invoking user.
- The preview (`plan`) says it in a note on the drop-in's entry. As root (the GUI's preview through the daemon, `sudo linux-setup plan`) it runs the check: the entry shows the drop-in with what the check found, or the action `unchanged` with the reason and what to do. Without root it cannot run the check (`sshd -T` needs root) and says that harden decides. In the GUI an answer that changes between the preview and the run ends in a new preview: the daemon binds the consent to the plan.
- Keyboard-interactive login is a second way to log in with a password: with `UsePAM yes`, sshd asks PAM, and PAM usually asks for the account's password, even with `PasswordAuthentication no` (sshd_config(5) says to disable one of the two). The drop-in leaves `KbdInteractiveAuthentication` as it is. When `sshd -T` shows `kbdinteractiveauthentication yes` together with `usepam yes`, the check reports `ssh.kbd_interactive_with_pam` (medium). It has no automatic fix: set `KbdInteractiveAuthentication no` where sshd reads it first (the files in `/etc/ssh/sshd_config.d/` come before `/etc/ssh/sshd_config` on Debian and Ubuntu, and sshd takes the first value it reads), run `sudo sshd -t`, reload sshd and confirm with `sudo sshd -T`. Ubuntu's shipped `/etc/ssh/sshd_config` sets it to no.

## 📦 Automatic security updates
- `unattended-upgrades` + `apt-listchanges` installed and enabled via `/etc/apt/apt.conf.d/20auto-upgrades`

## 🛡️ AppArmor
- `apparmor` + `apparmor-utils` installed, service enabled; verify flags disabled/complain-mode

## 🦅 Falco Runtime Security (desktop/server profiles)
- Installed via `install-falco.sh` (official repo / AUR), unit auto-selected (prefers `falco-modern-bpf`)
- Local rules: `security/config/falco_rules_local.yaml` → `/etc/falco/falco_rules.local.yaml`

## 📁 AIDE file integrity (desktop/server profiles)
- Tuned `security/config/aide.conf` → `/etc/aide/aide.conf`
- Baseline: harden takes it at its very end, after the last step that writes below the watched trees (`/etc`, `/usr`, ...), so a fresh harden is not reported against itself
- Every later harden renews the baseline at its end. First it records what the check says against the old baseline (the findings of `check-aide.sh`) in `/var/lib/linux-setup/reports/aide_pre_renew_report.json`, so a renewal never swallows a change unseen; look at that file before you trust the new baseline. When the check found changes, the harden run lists them among its findings as `aide.baseline_renewed`, with the numbers of added, removed and changed entries
- Accept changes outside harden (for example after package updates you have looked at): `sudo bash scripts/install-aide.sh --renew`. It runs `aide --update` (aide(1): checks the database and writes a new one; the new database goes to `aide.db.new`), records the report as above, moves `aide.db.new` over `/var/lib/aide/aide.db` and clears the last check report. Without a baseline it takes one. It is not run automatically on package updates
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
| `apt update` | the package lists are 6 hours old or older, or there are none. Their age is that of `/var/lib/apt/periodic/update-success-stamp`, which apt touches after every successful update (the hook `APT::Update::Post-Invoke-Success` in `/etc/apt/apt.conf.d/15update-stamp`, package `update-notifier-common`); without that file, that of the newest list in `/var/lib/apt/lists`. When the install fails after a skipped update, harden runs `apt update` once and installs again; a second failure ends the run | `LS_APT_LISTS_MAX_AGE` (seconds, default 21600; 0 updates every time), `LS_APT_UPDATE_STAMP`, `LS_APT_LISTS_DIR` |
| `rkhunter --propupd` | `/var/lib/dpkg/status`, which dpkg rewrites when a package changes, is newer than rkhunter's property database `/var/lib/rkhunter/db/rkhunter.dat`, or that database is missing or empty | `LS_RKHUNTER_DAT`, `LS_DPKG_STATUS` |
| Falco package (`install-falco.sh`) | the `falco` package is not installed | |
| The daemon's venv, and `pip install dbus-next` | the venv is missing; `dbus_next` cannot be imported from it | |

A harden run says in its output whether `apt update` and
`rkhunter --propupd` ran or were skipped, and why. `rkhunter --propupd`
takes every file as it is as genuine, so running it less often also
accepts fewer changes unseen.

Still on every harden: `apt install` (it changes nothing for packages that
are installed), the config files, units and timers, the daemon deployment,
the AIDE installer with its own `apt-get update` (desktop and server
profiles) and the renewal of the AIDE baseline at the end.

Not run by harden: the scanners. Lynis and chkrootkit run in `audit`
(`sudo bash scripts/provision-security.sh audit`, or `linux-setup audit`);
a quick audit (`--quick`, the GUI's Run Quick Audit) leaves chkrootkit out, the GUI's Run Full Audit runs it.
A harden run says so in its output and with the finding
`scan.not_run_in_harden` (severity info): before, its findings held Lynis'
warnings, and a shorter list is no improvement.

Always fresh, never cached:

- At the end of every harden and every audit: the firewall state (`ufw status`), the baseline check (`verify-security-json.sh`) and the process check (`verify-processes.sh`).
- In every audit: Lynis, and chkrootkit unless the audit is quick.
- Whenever they are started (weekly timer, GUI button, script): the AIDE check (`check-aide.sh`) and the compliance scan (`compliance-scan.sh`). The baseline check shows the findings of their last run.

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
- `linux-setupd.service` (canonical unit in `security/systemd/`) installed and enabled

➡️ **See also:** [🔍 Audit & Reporting](Audit-&-Reporting.md)

---

🧭 **Navigation:** ⬅️ [Previous: Security Verification](Security-Verification.md) · 🏠 [Home](Home.md) · ➡️ [Next: Supported Distributions](Supported-Distributions.md)
