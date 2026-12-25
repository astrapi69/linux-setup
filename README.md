# 💻 linux-setup

A **modular, open-source Linux setup and hardening toolkit**, combining dotfiles, automation scripts, and a full
**Security Dashboard (Qt GUI)** for proactive defense.
Tested on **Ubuntu**. Debian is expected to work (the provisioner is apt-based), but is not covered by CI. On Arch and Manjaro the verification scripts, the TUI and some installers have a pacman path, but the provisioner (`audit`, `harden`, `fix`, and with `harden` `make install-stack` and the TUI's install entry) needs apt and stops. Fedora and openSUSE are not supported. See [Supported Distributions](docs/wiki/Supported-Distributions.md).

> 🛡️ One command to secure your Linux system: provision, audit, detect, and recover. The GUI asks for your consent, after showing what will change, before any root change.

> **Status:** development is paused after release 1.0.0 (2026-12-25); no further work is planned for now. What the release holds, and its known issues, are in the [CHANGELOG](CHANGELOG.md). There is no support: the software is used at one's own risk, see [SECURITY.md](SECURITY.md).

---

## 📦 Project Structure

```text
linux-setup/
├── dotfiles/                # Modular shell configs (.aliasesrc, .aptrc, etc.)
├── scripts/                 # Core shell & provisioning scripts
│   ├── provision-security.sh      # audit | harden | fix | plan modes
│   ├── verify-security*.sh        # Verification (human-readable / JSON)
│   ├── verify-processes.sh        # Process snapshot check
│   ├── check-aide.sh              # AIDE integrity check → findings
│   ├── compliance-scan.sh         # OpenSCAP CIS/STIG scan (opt-in)
│   ├── rollback.sh                # Config backup list / restore
│   ├── linux-setup-ui.sh          # Interactive TUI
│   └── install-*.sh               # Component & software installers
├── backend/                 # Python: D-Bus daemon, CLI, auth (polkit), settings
├── gui/                     # Qt GUI Dashboard (PySide6 + qasync)
├── security/                # Baselines & units
│   ├── config/              # sysctl, SSH, Falco, auditd, fail2ban, AIDE, allowlist
│   ├── profiles/            # desktop / server / minimal
│   └── systemd/             # Canonical timer units (single source of truth)
├── packaging/               # D-Bus conf, polkit policy
├── tests/                   # bats (shell) + pytest (python), TDD
├── docs/wiki/               # Full documentation (in-repo wiki)
├── Makefile                 # Task runner: test, lint, audit, harden, verify, ...
├── pyproject.toml           # Poetry config & dependencies
├── bootstrap.sh             # Development environment bootstrap
└── LICENSE
```

---

## 🚀 Quick Start (Recommended)

### 1️⃣ Clone the Repository

```bash
git clone https://github.com/astrapi69/linux-setup.git ~/linux-setup
cd ~/linux-setup
```

### 2️⃣ Preview (optional, no root)

```bash
bash scripts/provision-security.sh plan --profile desktop
```

### 3️⃣ Provision the Security Stack

```bash
sudo bash scripts/provision-security.sh harden --profile desktop
```

This command installs and configures (idempotent; the config files listed in [Rollback & Recovery](docs/wiki/Rollback-&-Recovery.md) are backed up before they change):

* **Firewall (UFW)**: deny incoming; OpenSSH allowed before enabling; egress per profile
* **Fail2ban**: SSH brute-force protection (24h bans)
* **sysctl + SSH baselines**: following dev-sec os-hardening / ssh-hardening
* **unattended-upgrades**: automatic security updates
* **AppArmor**: installed and enabled
* **Falco**: runtime detection with local rules
* **AIDE**: file integrity baseline + weekly check timer
* **Lynis, rkhunter, chkrootkit, auditd**: audit & malware tooling
* **Canonical systemd timer**: daily verification @07:00 (root-owned scripts)
* **Markdown report** → `~/linux-setup-report/latest.md`

Profiles: `desktop` (default), `server` (egress deny + allowlist), `minimal` (no Falco/AIDE).

harden runs no scanner: Lynis and chkrootkit run in `audit`. A repeated harden skips `apt update` and `rkhunter --propupd` while their effect is fresh; see [What harden skips, and what always runs fresh](docs/wiki/Hardening-Guide.md#what-harden-skips-and-what-always-runs-fresh).

---

## 🖥️ GUI Dashboard (Qt)

The GUI runs **without root privileges**; root changes require
**polkit authentication to read → preview report → explicit consent → polkit authentication to change → outcome report**
(two polkit actions, read and manage; see [Password prompts](docs/wiki/GUI-Dashboard-(Qt).md#password-prompts)).

```bash
poetry install --with gui
poetry run linux-setup-gui
```

Features:

* 🔍 Audit, process check, AIDE check, compliance scan — findings as severity cards
* 🛠️ Apply fixes / harden with the consent flow (harden bound to the previewed plan)
* 🔄 Backups browser: inspect and restore the backups of every file `rollback.sh` restores (a restored SSH file is validated with `sshd -t`)
* ⚙️ Settings dialog (user + system level)
* 📄 Open the latest Markdown report

> Requires **Python ≥3.10, <3.14** and Qt runtime (`PySide6`, `dbus-next`, `qasync`).

---

## 💡 Text-Based Interface (TUI)

For SSH or server environments:

```bash
bash scripts/linux-setup-ui.sh
```

Verification, full and quick audit, the preview of harden and harden after it, installs, services, Falco validation, process check, compliance scan, targeted fix, AIDE check, backup list and restore, the last run and your settings, all without a GUI.

---

## 🧰 Unified CLI

```bash
poetry run linux-setup plan            # read-only preview
poetry run linux-setup audit --quick
poetry run linux-setup harden --yes    # automation (interactive: consent prompt)
poetry run linux-setup processes --json
poetry run linux-setup aide --json     # AIDE check (root; without root it checks nothing)
poetry run linux-setup rollback list
poetry run linux-setup config list
```

`audit`, `harden`, `fix`, `aide` and `rollback` run the scripts directly, not through the D-Bus daemon, and need root.

See the [CLI & Script Reference](docs/wiki/CLI-&-Script-Reference.md) for the full capability matrix.

---

## ⚙️ Apply Shell Setup (Optional)

```bash
bash scripts/install.sh
source ~/.bashrc   # or source ~/.zshrc
```

This merges modular dotfiles and sets up convenient aliases for cleanup and maintenance.

---

## 🔄 Cleanup Utilities

After setup, you can use:

```bash
cleanup             # Runs apt/pacman cleanup and updates
cleanupThumbnails   # Clears cached thumbnails
```

---

## 🧩 Optional Software Installers

Run any installer individually:

```bash
bash ./scripts/install-git.sh
bash ./scripts/install-chromium.sh
bash ./scripts/install-gimp.sh
```

Each script is standalone, so you can choose what you need without bloat.

---

## 🪪 Live USB Creation (Advanced)

Safely create bootable Linux USB drives using:

```text
py_script/py_script_create_live_usb_dryrun_doc.md
```

Includes validation, device detection, and dry-run safety before writing with `dd`.

---

## 🧑‍💻 Development

```bash
make deps     # development tooling (bats, shellcheck, shfmt, pytest)
make test     # all tests (TDD: tests first, then implementation)
make lint     # shellcheck + shfmt + bash -n
make help     # all targets
```

Workflow: issues first (English), feature branches from `develop`, PRs with
green CI, releases via GitFlow. See the [Development Wiki](docs/wiki/Development.md)
and [Contributing](docs/wiki/Contributing.md).

---

## 🧠 Related Documentation

Explore more in the [in-repo Wiki](docs/wiki/Home.md):

* [⚡ Quick Start](docs/wiki/Quick-Start.md)
* [🛡️ Hardening Guide](docs/wiki/Hardening-Guide.md)
* [🔒 Security Verification, Falco & TUI](docs/wiki/Security-Verification.md)
* [🖥️ GUI Dashboard (Qt)](docs/wiki/GUI-Dashboard-(Qt).md)
* [⚙️ Configuration & Profiles](docs/wiki/Configuration-&-Profiles.md)
* [🔄 Rollback & Recovery](docs/wiki/Rollback-&-Recovery.md)
* [❓ FAQ & Troubleshooting](docs/wiki/FAQ-&-Troubleshooting.md)

Security policy: [SECURITY.md](SECURITY.md) · Changelog: [CHANGELOG.md](CHANGELOG.md)

---

## 📄 License

Licensed under the **MIT License**.
See [`LICENSE`](./LICENSE) for details.
