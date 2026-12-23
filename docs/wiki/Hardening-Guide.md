# 🛡️ Hardening Guide — Baseline Protections

What `sudo bash scripts/provision-security.sh harden [--profile desktop|server|minimal]`
installs and configures (idempotent, apt-based; every config change is
backed up first — see [Rollback & Recovery](Rollback-&-Recovery.md)):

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
  skipped and the drop-in is not applied. Install it first with the
  existing installer: `bash scripts/install-openssh-server.sh`
- Drop-in: `security/config/ssh/00-linux-setup.conf` → `/etc/ssh/sshd_config.d/00-linux-setup.conf`
- PermitRootLogin no, PasswordAuthentication no, MaxAuthTries 3, modern Ciphers/MACs/Kex
- Validated with `sshd -t` before reload; removed again on validation failure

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
- `chkrootkit`, `rkhunter` (signatures updated), `lynis`
- Daily verification via the canonical `security-check.timer` (07:00)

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

➡️ **Next:** [🔍 Audit & Reporting](Audit-&-Reporting.md)

---

🧭 **Navigation:** ⬅️ [Previous: Security Verification](Security-Verification.md) · 🏠 [Home](Home.md) · ➡️ [Next: Supported Distributions](Supported-Distributions.md)
