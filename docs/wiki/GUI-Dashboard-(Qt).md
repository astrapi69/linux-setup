# 🖥️ GUI Dashboard (Qt) — Visual Security Control

The GUI runs **without root privileges**. All system changes go through
the D-Bus daemon (`org.astrapi.LinuxSetup1`) with polkit authentication
and the consent flow below.

## 📦 Setup & Launch

```bash
poetry install --with gui
poetry run linux-setup-gui
```

(Alternative venv: `pip install PySide6 dbus-next qasync`, then `python gui/app.py`.)

## 🧭 Buttons

| Button | Action |
|--------|--------|
| Run Quick Audit | Read-only audit (uses your default profile from Settings) |
| Check Processes | Process snapshot check, findings shown as cards |
| AIDE Check | File integrity check (can take a while) |
| Compliance Scan | OpenSCAP CIS scan (installer downloads the SCAP content) |
| Backups | Backup browser: select → confirm → restore (validated for sshd) |
| Apply All Safe Fixes | Harden with the full consent flow (below) |
| Apply All Fixes | Apply every **fixable** finding in the current view (consent list, then sequential) |
| Show All Details | Expand/collapse the details of all finding cards |
| Open Full Report | Opens `~/linux-setup-report/latest.md` |
| Settings | Settings dialog (General / System tabs) |

The central area has two parts (issue #128):
- **Output log** (monospace, read-only): shell-like output of every action,
  timestamped — the same text the commands print on the shell.
- **Finding cards** below: severity-colored, each with a **Details** toggle
  (id, severity, source, pid/exe, detail).

### Fixable vs. informational findings

**Apply Fix** appears only for findings with an implemented fix:

| Fix id | Effect |
|--------|--------|
| `ssh.password_auth_enabled` | Disables SSH password auth (validated, backup first) |
| `firewall.disabled` | Enables UFW |
| `lynis.KRNL-5830` | Notes reboot required for kernel patches |

All other findings (process, sysctl, SSH baseline, updates, AppArmor,
USBGuard, AIDE, compliance) are **informational** — they show Details but
no Apply Fix button; remediation is via the Hardening Guide or harden.

## 🔐 Consent flow (issue #86)

1. **Preview** — read-only `Preview` returns the plan (packages, config
   writes with create/update/unchanged, services, firewall per profile).
2. **Report + consent** — the plan is shown; nothing is applied before an
   explicit click on *Apply changes*.
3. **Authentication** — polkit (`org.astrapi.linux-setup.manage`,
   `auth_admin_keep`) authorizes the caller.
4. **Plan binding** — the daemon remembers the previewed plan hash per
   caller; `Harden` refuses if the plan changed since consent.
5. **Outcome report** — after the run: what was applied, status, findings.

Root-change consent cannot be disabled in Settings.

## ⚙️ Settings (issue #88)

- **General** (user-level, `~/.config/linux-setup/settings.json`): default
  profile, refresh interval, auto-open report, notifications, preview
  before read-only actions.
- **System** (via daemon, `/etc/linux-setup/settings.json`): automatic
  updates, timer schedule, mail recipient, process allowlist, expected
  listeners. Changes show **old → new**, need confirmation + polkit.

## 🔌 D-Bus interface (overview)

Read-only (no polkit): `Version`, `Preview`, `ProcessCheck`, `AideCheck`,
`ComplianceScan`, `ListBackups`, `GetLatest`, `GetSettings`.
Guarded (polkit): `Audit`, `Harden` (plan-bound), `Fix`, `RestoreBackup`,
`SetSettings`. Contract: `backend/dbus-interfaces/org.astrapi.LinuxSetup1.xml`.

> **PySide6** needs a working Qt platform plugin (xcb on X11/Wayland).

## 🛠️ Troubleshooting: GUI cannot connect

If the GUI reports it cannot connect to `org.astrapi.LinuxSetup1`, the
daemon is not running. It is installed and started by `harden`
(issue #108). Manual start (root, dbus-next required):

```bash
sudo /usr/local/lib/linux-setup/venv/bin/python \
  /usr/local/lib/linux-setup/backend/linux_setupd.py
```

Check: `systemctl status linux-setupd.service`.

**After updating linux-setup**, restart the daemon so new D-Bus methods
and code are live (a stale daemon answers UnknownMethod for new buttons):

```bash
sudo systemctl restart linux-setupd.service
```

`harden` does this automatically since issue #120.
