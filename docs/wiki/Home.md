# 🛡️ Linux Setup – Secure by Default

> **Mission:** Bring enterprise-grade Linux security to every desktop, with one command.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Built with Python](https://img.shields.io/badge/Python-3.11+-yellow)](#)
[![Contributions Welcome](https://img.shields.io/badge/contributions-welcome-brightgreen.svg)](Contributing)

`linux-setup` is a **modular security-hardening tool** for Linux desktops and servers.  
It automates configuration, auditing, and reporting for key defensive tools.

### ✳️ Features
- 🔒 **Hardens**: UFW, Fail2ban, Lynis, auditd, Falco  
- 🧠 **Analyzes** system with actionable guidance  
- 🖥️ **GUI Dashboard** for live findings and fixes  
- 📅 **Scheduled audits** + rollback protection  
- 🧰 **CLI/TUI tools** for offline or headless systems  

---

## 🧭 Navigation
➡️ Start here: [⚡ Quick Start](Quick-Start)  
Then explore:

- [🔒 Security Verification, Falco & TUI](docs/wiki/Security-Verification)
- [🖥️ GUI Dashboard (Qt)](docs/wiki/GUI-Dashboard-(Qt))
- [🛡️ Hardening Guide](docs/wiki/Hardening-Guide)
- [🧰 CLI & Script Reference](docs/wiki/CLI-&-Script-Reference)
- [❓ FAQ & Troubleshooting](FAQ-&-Troubleshooting)
- [💡 Contributing](Contributing)

```mermaid
flowchart TD
    subgraph User
    CLI --> Backend
    GUI --> Backend
    end
    Backend -->|D-Bus| Daemon
    Daemon --> SystemTools[UFW / Fail2ban / Lynis / auditd]
```