# 🛡️ Linux Setup – Secure by Default

> **Mission:** Bring enterprise-grade Linux security to every desktop, with one command.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](../../LICENSE)
[![Built with Python](https://img.shields.io/badge/Python-3.11+-yellow)](#)
[![Contributions Welcome](https://img.shields.io/badge/contributions-welcome-brightgreen.svg)](Contributing.md)

`linux-setup` is a **modular security-hardening tool** for Linux desktops and servers.
It integrates mature tools (Lynis, Falco, AIDE, dev-sec baselines, OpenSCAP, USBGuard)
instead of reinventing them — own code is the glue: provisioning, findings, interfaces.

### ✳️ Features
- 🔒 **Hardens**: UFW (per-profile egress), Fail2ban, auditd, sysctl + SSH baselines (dev-sec), AppArmor, unattended-upgrades
- 🦅 **Detects**: Falco runtime rules, process snapshot check, AIDE file integrity (weekly), optional OpenSCAP compliance, chkrootkit/rkhunter
- 🔄 **Recovers**: automatic config backups + validated rollback
- 🔐 **Consent flow**: GUI runs unprivileged; root changes need preview report → explicit consent → polkit → outcome report
- ⚙️ **Settings**: GUI dialog + CLI config (user and system level)
- 🎛️ **Profiles**: desktop / server (egress deny + allowlist) / minimal
- 🖥️ **Full parity**: Qt GUI, unified CLI and TUI reach the same capabilities
- 📅 **Scheduled audits**: one canonical daily timer + weekly AIDE timer

---

## 🧭 Navigation
➡️ Start here: [⚡ Quick Start](Quick-Start.md)
Then explore:

- [🔒 Security Verification, Falco & TUI](Security-Verification.md)
- [🛡️ Hardening Guide](Hardening-Guide.md)
- [🖥️ GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md)
- [🧰 CLI & Script Reference](CLI-&-Script-Reference.md)
- [⚙️ Configuration & Profiles](Configuration-&-Profiles.md)
- [📅 Scheduling & Automation](Scheduling-&-Automation.md)
- [🔍 Audit & Reporting](Audit-&-Reporting.md)
- [🔄 Rollback & Recovery](Rollback-&-Recovery.md)
- [❓ FAQ & Troubleshooting](FAQ-&-Troubleshooting.md)
- [💡 Contributing](Contributing.md)

```mermaid
flowchart TD
    subgraph User
    CLI --> Backend
    GUI --> Backend
    TUI --> Scripts
    end
    Backend -->|D-Bus + polkit| Daemon
    Daemon --> Scripts[provision / verify / check scripts]
    Scripts --> SystemTools[UFW / Fail2ban / Lynis / auditd / Falco / AIDE]
```

---

🧭 **Navigation:** 🏠 [Home](Home.md) · ➡️ [Next: Quick Start](Quick-Start.md)
