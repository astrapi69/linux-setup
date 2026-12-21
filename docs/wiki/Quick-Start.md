# ⚡ Quick Start Guide — *Harden Your Linux in 5 Minutes*

> **Goal:** Turn any fresh Linux install into a secure, auditable system with a single command.

---

## 🧰 Step 1 — Clone the Repository

```bash
git clone https://github.com/astrapi69/linux-setup.git
cd linux-setup
```

---

## ⚙️ Step 2 — Run the Provisioner

This command installs and configures the full security baseline (idempotent and safe to re-run):

```bash
sudo bash scripts/provision-security.sh
```

It automatically sets up:

* 🔥 **Firewall (UFW)** — Deny incoming, allow outgoing
* 🚫 **Fail2ban** — Blocks SSH brute-force attempts
* 🧠 **Lynis, RKHunter, Chkrootkit** — System audit & malware checks
* 🧾 **auditd** — Kernel-level audit logging
* ⏱️ **Systemd timer** — Daily verification at 07:00

> ⚠️ Currently apt-based only (Debian, Ubuntu). Arch/Manjaro, Fedora and openSUSE are listed in the wiki but the provisioner is not yet ported to them.

All actions are logged under `/var/log/linux-setup/`.

---

## 📄 Step 3 — View the Security Report

After the first run:

```bash
xdg-open ~/linux-setup-report/latest.md
```

Or check the JSON result (for automation or CI):

```bash
cat /var/log/linux-setup/provision-security_*.json | jq .
```

> 🆕 If your report opens to `/root/...`, update to the latest version — reports now save automatically to your own home folder.

---

## 🧭 Step 4 — Manage & Verify

### 🔹 TUI (Text Menu)

```bash
bash scripts/linux-setup-ui.sh
```

→ Run audits, apply fixes, inspect logs interactively.

### 🔹 GUI Dashboard

```bash
poetry install --with gui
poetry run linux-setup-gui
```

→ Visualize findings and apply safe fixes (requires PySide6, Python 3.9–3.13).

> ⚠️ `python gui/app.py` does not work directly because the package uses relative imports. Use the Poetry entry point above.

---

## ✅ That’s It!

You now have a **secure, auditable, and monitored Linux system** — hardened by default, verified daily.
Continue with:

* [🛡️ Hardening Guide](docs/wiki/Hardening-Guide) — What gets configured
* [🔒 Security Verification, Falco & TUI](docs/wiki/Security-Verification) — Detailed usage
* [🖥️ GUI Dashboard (Qt)](docs/wiki/GUI-Dashboard-(Qt)) — Visual control

---
