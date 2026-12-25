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
- 🔐 **Consent flow**: GUI runs unprivileged; root changes need polkit (read) → preview report → explicit consent → polkit (manage) → outcome report
- ⚙️ **Settings**: GUI dialog (user and system level) + CLI config (user level)
- 🎛️ **Profiles**: desktop / server (egress deny + allowlist) / minimal
- 🖥️ **Three interfaces**: Qt GUI, unified CLI and TUI; the [capability matrix](CLI-&-Script-Reference.md#capability-matrix-issue-78) shows what each one reaches
- 📅 **Scheduled checks**: one canonical daily verification timer + weekly AIDE timer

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
    CLI
    GUI
    TUI
    end
    GUI -->|D-Bus, polkit for root changes| Daemon
    Daemon --> Backend[backend library]
    CLI --> Backend
    Backend --> Scripts[provision / verify / check scripts]
    CLI --> Scripts
    TUI --> Scripts
    Scripts --> SystemTools[UFW / Fail2ban / Lynis / auditd / Falco / AIDE]
```

---

🧭 **Navigation:** 🏠 [Home](Home.md) · ➡️ [Next: Quick Start](Quick-Start.md)
