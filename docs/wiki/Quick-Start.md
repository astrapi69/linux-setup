# ⚡ Quick Start Guide — *Harden Your Linux in 5 Minutes*

> **Goal:** Turn a fresh Ubuntu or Debian install into a secure, auditable system with a single command.

---

## 🧰 Step 1 — Clone the Repository

```bash
git clone https://github.com/astrapi69/linux-setup.git
cd linux-setup
```

---

## 🔎 Step 2 — Preview (optional, no root)

See what harden would do before touching anything:

```bash
bash scripts/provision-security.sh plan --profile desktop
```

---

## ⚙️ Step 3 — Run the Provisioner

Idempotent and safe to re-run; the config files listed in
[Rollback & Recovery](Rollback-&-Recovery.md) are backed up before they change:

```bash
sudo bash scripts/provision-security.sh harden --profile desktop
```

It automatically sets up:

* 🔥 **UFW** — deny incoming, OpenSSH allowed before enabling; outgoing per profile
* 🚫 **Fail2ban** — SSH brute-force protection (24h bans)
* 🧮 **sysctl + SSH baselines** — following dev-sec os/ssh-hardening
* 📦 **unattended-upgrades** — automatic security updates
* 🛡️ **AppArmor** — installed and enabled
* 🦅 **Falco** — runtime detection with local rules
* 📁 **AIDE** — file integrity baseline + weekly check timer
* 🧠 **Lynis, rkhunter, chkrootkit, auditd** — audit & malware tooling
* ⏱️ **Canonical timer** — daily verification at 07:00 (root-owned scripts)

Profiles: `desktop` (default), `server` (egress deny + allowlist), `minimal`
(no Falco/AIDE). The provisioner is apt-based (Debian/Ubuntu); other
distros: see [Supported Distributions](Supported-Distributions.md).

Dependencies: the provisioner installs its own hard dependencies
(`jq`, `python3-venv`, `curl`, `gnupg`) and fails fast with a clear
message if `jq`/`python3` cannot be provided (issue #124).

All actions are logged under `/var/log/linux-setup/`.

---

## 📄 Step 4 — View the Security Report

```bash
xdg-open ~/linux-setup-report/latest.md
```

Machine-readable: `jq '.findings[]' /var/log/linux-setup/provision-security_*.json`

---

## 🖥️ Step 5 — GUI (optional)

```bash
poetry install --with gui
poetry run linux-setup-gui
```

The GUI runs unprivileged; root changes require preview + consent + polkit.
See [GUI Dashboard](GUI-Dashboard-(Qt).md).

---

## 🧰 Handy make targets

```bash
make test              # bats + python tests
make lint              # shellcheck + shfmt + syntax
make audit             # read-only audit
make verify-processes  # process snapshot check
make rollback-list     # config backups
make help              # all targets
```

---

🧭 **Navigation:** ⬅️ [Previous: Home](Home.md) · 🏠 [Home](Home.md) · ➡️ [Next: Security Verification](Security-Verification.md)
