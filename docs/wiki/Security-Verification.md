# 🔒 Security Verification, Falco Setup & TUI — *linux-setup* Guide

This guide shows how to provision a secure baseline with **one command**, then manage and verify it via **TUI** or **CLI**.

---

## ⚡ One-Shot Provisioning (recommended)

After cloning, run:

```bash
sudo bash scripts/provision-security.sh
```

What it does (idempotent; backs up the config files listed in [Rollback & Recovery](Rollback-&-Recovery.md) before it changes them):

* Installs: `lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils auditd audispd-plugins unattended-upgrades apt-listchanges apparmor apparmor-utils`, plus Falco (`install-falco.sh`) and AIDE (`install-aide.sh`) in the desktop/server profiles
* Writes `/etc/default/linux-setup` with `LS_REPO`, `LOG_DIR`, `LS_PROFILE`
* Applies configs (each backed up to `/var/backups/linux-setup/` first when its content changes):

  * `security/config/fail2ban/jail.local` → `/etc/fail2ban/jail.d/linux-setup.local`
  * `security/config/audit.rules` → `/etc/audit/rules.d/linux-setup.rules`
  * `security/config/sysctl-hardening.conf` → `/etc/sysctl.d/99-linux-setup.conf` (applied via `sysctl --system`)
  * `security/config/ssh/00-linux-setup.conf` → `/etc/ssh/sshd_config.d/00-linux-setup.conf` (validated with `sshd -t` before reload; only when `scripts/check-ssh-key-login.sh` confirms key login over SSH for the invoking user, otherwise this run does not touch SSH and reports `ssh.baseline_not_applied`; see the SSH baseline in the [Hardening Guide](Hardening-Guide.md) for what the check evaluates)
  * `security/config/falco_rules_local.yaml` → `/etc/falco/falco_rules.local.yaml`
  * `security/config/aide.conf` → `/etc/aide/aide.conf` (+ baseline init)
* Enables UFW (deny incoming; OpenSSH allowed first; outgoing per profile — server: deny + allowlist)
* Installs the canonical units from `security/systemd/` (daily @ 07:00) and
  the verify scripts to `/usr/local/lib/linux-setup/scripts/` (root-owned);
  AIDE adds a weekly `aide-check.timer` (Sun 04:00)
* Prefers `falco-modern-bpf` (`install-falco.sh` stops the Falco units first, then enables and starts the preferred one; it disables none)
* Runs the process snapshot check and merges its findings into the report

Status & logs:

```bash
systemctl status security-check.service
systemctl list-timers | grep security-check
sudo sh -c 'ls -1t /var/log/linux-setup/security_check_*.log 2>/dev/null | head -n 1 | xargs -r tail -n 200'
```

harden makes `/var/log/linux-setup` readable for root and the group adm
only (mode 0750), so the file names are listed as root: as another user
the pattern matches nothing.

---

## 🖥️ Linux-Setup TUI (interactive menu)

The **TUI** wraps verification, installs, services, and logs in one menu.

### Prerequisites

```bash
# Debian/Ubuntu
sudo apt-get install -y whiptail jq

# Manjaro/Arch
sudo pacman -S --needed dialog jq   # 'dialog' is a fine fallback

# Fedora/RHEL
sudo dnf install -y newt jq         # 'newt' provides whiptail

# openSUSE
sudo zypper install -y dialog jq
```

On Fedora and openSUSE the menu starts, but the package checks and the
installers (apart from `install-jq.sh`) support only apt and pacman; see
[Supported Distributions](Supported-Distributions.md).

### Start

```bash
bash scripts/linux-setup-ui.sh
```

### Menu actions

* **Verify** — runs `verify-security-json.sh` → JSON report
* **Summary**: the last run as the CLI's `latest` reports it, read as root through sudo (harden makes `/var/log/linux-setup` readable for root and the group adm only), in the words the CLI prints after a run: mode, profile, status, findings and the report
* **Verify-Summary**: compact view of the last verification JSON (what Summary showed before)
* **Apply**: shows the install/enable/start commands from the JSON and runs them after a yes
* **Audit** and **Audit-quick**: after a yes, run `provision-security.sh audit` (with `--quick`: without chkrootkit) as root through sudo, with the profile picked under Plan, as the CLI's `audit` and `audit --quick` do. The audit changes no configuration. Its output shows on the terminal while it runs; then a box says how the run ended and holds the output, and a last box names the run's report and JSON
* **Plan**: pick a profile (desktop, server or minimal); shows the CLI's `plan` for it, the preview of what harden would change, in a box that scrolls. No root. The profile picked here is the one Install and the audits use, desktop until one is picked
* **Install**: shows the preview of the profile picked under Plan, then asks, then runs `provision-security.sh harden --profile <profile>` (see One-Shot Provisioning above) as root through sudo; when the preview failed it asks nothing and runs nothing. Its output shows on the terminal while it runs, and a box at the end says how the run ended and holds the output. harden needs apt: on Arch and Manjaro it stops
* **Single** — install one component (ufw, fail2ban, chkrootkit, rkhunter, lynis, falco, auditd, jq…)
* **Services** — manage systemd units
* **Logs** — quick viewers for Falco/Fail2ban/Auditd and the daily security report
* **Falco-Val** — validate local Falco rules
* **Fix**: offers the findings of the last run (the CLI's `latest`, read as root) that have an automatic fix (see Fixable findings in the CLI & Script Reference); for the picked one it shows what the fix changes, the text the CLI shows before its fix, asks, and has the CLI apply it as root through sudo (`linux-setup fix <id> --yes`)
* **AIDE**: after a yes, runs `check-aide.sh` as root through sudo, as the GUI's AIDE Check does, and shows how it ended, what the script said (that AIDE is not installed, for one) and its findings (without a baseline: AIDE's own message)
* **Rollback** and **Restore**: list the config backups, and restore one onto the file it was taken from, through `rollback.sh` as root through sudo; what `rollback.sh` refuses is shown as refused (see Rollback & Recovery)
* **Settings**: lists your settings (`linux-setup config list`, not as root: they are yours, in `~/.config/linux-setup`); a picked one gets a new value through `linux-setup config set`, which checks it, and a value it refuses is shown as refused with its reason

---

## 🧪 Pre-Install Check (dry run)

See what’s missing before installing:

```bash
bash scripts/verify-security-json.sh
cat ~/tmp/linux_setup_security_report.json | jq .
```

The JSON report includes **ready-to-run commands** under `.commands` (install packages, enable/start services).

---

## ⚙️ Full Stack Installation (manual/CLI)

linux-setup installs its security stack one way: `harden`, described in
One-Shot Provisioning above. `make install-stack` is the same as
`make harden`; both run:

```bash
sudo bash scripts/provision-security.sh harden --profile desktop
```

The one-off installers below install a single component each.

---

## 🔍 Verify Falco

**Service state:**

```bash
systemctl status falco-modern-bpf.service falco-bpf.service falco.service --no-pager
```

✅ Exactly **one** driver should be running. `falco-modern-bpf` is preferred; `install-falco.sh` disables no unit, so disable `falco-bpf` yourself if it is enabled.

**Validate local rules:**

```bash
sudo falco --validate /etc/falco/falco_rules.local.yaml
```

**Quick rule signal (optional):**

```bash
echo '#!/bin/bash' > /tmp/test.sh && chmod +x /tmp/test.sh
/tmp/test.sh
journalctl -u falco-modern-bpf.service -S -5m --no-pager | grep "Executable-looking file" || true
```

**Read the alerts:**

The verification reads the alerts of priority warning and above that Falco
wrote to the journal of its running unit since the run before, and reports
them as one finding, `falco.alerts` (see
[Audit & Reporting](Audit-&-Reporting.md#falco-alerts)). Its solution is the
command that lists them, for example:

```bash
sudo journalctl --unit=falco-modern-bpf.service --since="2026-12-23 06:50:00 UTC" --priority=warning
```

---

## 📊 Run a Security Report Manually

```bash
sudo systemctl start security-check.service
sudo sh -c 'ls -1t /var/log/linux-setup/security_check_*.log 2>/dev/null | head -n 1 | xargs -r cat'
```

The service runs `verify-security.sh`, which runs `verify-security-json.sh`
and then prints a findings summary. The log includes:

* Packages, key binaries and services (the Falco units when the profile expects Falco)
* Falco local rules validation
* sysctl and SSH baselines, automatic updates, AIDE database, AppArmor, USBGuard
* UFW status
* The findings summary; the JSON report goes to `/var/lib/linux-setup/reports/security_report.json`

---

## 🔄 Post-Install Verify

```bash
bash scripts/verify-security-json.sh
cat ~/tmp/linux_setup_security_report.json | jq .
```

Expected:

* All packages installed
* All binaries present
* All services running
* `falco_rules_validation = "ok"`

---

## 🧩 One-Off Installers (CLI)

```bash
# Security
bash scripts/install-ufw.sh
bash scripts/install-fail2ban.sh
bash scripts/install-chkrootkit.sh
bash scripts/install-rootkit-rkhunter.sh
bash scripts/install-lynis.sh
bash scripts/install-falco.sh
bash scripts/install-auditd.sh

# Tooling
bash scripts/install-jq.sh
```

---

## 🧰 Non-Interactive Automation (CI/Provisioning)

```bash
# 1) Verify → JSON
bash scripts/verify-security-json.sh --json-out /tmp/security_report.json

# 2) Apply from JSON
jq -r '.commands.install_packages // empty' /tmp/security_report.json | xargs -r -I{} bash -lc "{}"
jq -r '.commands.enable_services[]? '        /tmp/security_report.json | xargs -r -I{} bash -lc "{}"
jq -r '.commands.start_services[]? '         /tmp/security_report.json | xargs -r -I{} bash -lc "{}"

# 3) Full stack (idempotent, asks nothing; needs root)
sudo bash scripts/provision-security.sh harden --profile desktop
```

---

## 🧭 Troubleshooting

* **`security-check.service` fails to start or to run**
  The unit reads `/etc/default/linux-setup` (`EnvironmentFile=` without the
  `-` prefix, so the service does not start when the file is missing,
  systemd.exec(5)) and runs the root-owned script, appending its output to
  `$LOG_DIR/security_check_<date>.log`:

  ```
  ExecStart=/usr/bin/env bash -c 'exec bash /usr/local/lib/linux-setup/scripts/verify-security.sh >>"$${LOG_DIR:-/var/log/linux-setup}/security_check_$$(date +%%F).log" 2>&1'
  ```

  Ensure both files exist: `harden` and `install-security-timer.sh` install
  both. The unit does not use `LS_REPO`.

* **zsh “no matches found” on log globs**
  The directory is readable for root and the group adm only, so your
  shell cannot expand the pattern there. Quote it and let a shell run as
  root expand it:

  ```bash
  LAST_LOG=$(sudo sh -c 'ls -1t /var/log/linux-setup/security_check_*.log 2>/dev/null | head -n 1')
  [ -n "$LAST_LOG" ] && sudo tail -n 100 "$LAST_LOG"
  ```

* **Falco driver conflicts**
  Never run two drivers. `falco-modern-bpf` is preferred; disable `falco-bpf`.

---

## ✅ What the verification checks

`verify-security.sh` (human-readable) and `verify-security-json.sh` (JSON) check:

- Packages and key binaries (apt/pacman)
- Services: falco units, auditd, fail2ban, security-check.timer
- Falco local rules validation (`falco --validate`)
- **Falco alerts** of priority warning and above since the run before, from
  the journal of the running Falco unit (→ one `falco.alerts` finding: high
  when one is critical or above, otherwise medium)
- **sysctl baseline** vs `sysctl-hardening.conf` (deviations → `sysctl.*` findings)
- **SSH effective config** via `sshd -T`, else `sshd -G` (deviations → `ssh.*` findings; keyboard-interactive login together with PAM → `ssh.kbd_interactive_with_pam`; an SSH server whose configuration neither prints → `ssh.config_unreadable` (high), and the SSH baseline is not checked; see SSH baseline in the [Hardening Guide](Hardening-Guide.md))
- **Automatic updates** via `apt-config` (`updates.*` findings)
- **AppArmor** via `aa-status` (disabled → high, complain-mode → medium)
- **USBGuard** (optional): installed-but-not-running → finding
- **AIDE**: database present; merges the last `check-aide.sh` report
- **Compliance**: merges the last `compliance-scan.sh` report

The provision audit/harden modes additionally run the **process snapshot
check** (`verify-processes.sh`) and merge its findings, so everything ends
up in `latest.md` and the GUI.

---

## 📁 Key Files & Paths

| Purpose                 | Path                                         |
| ----------------------- | -------------------------------------------- |
| **Provisioning script** | `scripts/provision-security.sh`              |
| **TUI launcher**        | `scripts/linux-setup-ui.sh`                  |
| Falco rules (local)     | `/etc/falco/falco_rules.local.yaml`          |
| Auditd rules            | `/etc/audit/rules.d/linux-setup.rules`       |
| Fail2ban jail           | `/etc/fail2ban/jail.d/linux-setup.local`     |
| **Security reports**    | `/var/log/linux-setup/security_check_*.log`  |
| Systemd service         | `/etc/systemd/system/security-check.service` |
| Systemd timer           | `/etc/systemd/system/security-check.timer`   |
| JSON report (default)   | `~/tmp/linux_setup_security_report.json`     |

With this workflow — **TUI or CLI** — you get a **reproducible, verifiable** Linux security baseline for dev boxes, homelabs, and production hosts. 🚀


---

## 📋 Optional: CIS/STIG Compliance Scan (OpenSCAP)

Opt-in, not part of default hardening (issue #76):

```bash
bash scripts/install-openscap.sh          # scanner + SCAP content
bash scripts/compliance-scan.sh --profile cis
```

Failed rules become findings (`source: openscap`) in
`~/tmp/linux_setup_compliance_report.json`; `verify-security-json.sh`
merges the last report, so results surface in the GUI and reports.
Parse an existing XCCDF results file with `--parse-only <results.xml>`.

---

🧭 **Navigation:** ⬅️ [Previous: Quick Start](Quick-Start.md) · 🏠 [Home](Home.md) · ➡️ [Next: Hardening Guide](Hardening-Guide.md)
