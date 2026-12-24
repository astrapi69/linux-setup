# 🧩 Supported Distributions

| Distro | Status | Notes |
|--------|--------|-------|
| Ubuntu 22.04+ | ✅ | Tested in CI (`ubuntu-latest`) |
| Debian 12+ | ⚠️ | apt backend present, not tested in CI |
| Arch / Manjaro | ⚠️ | pacman backend present in `scripts/common.sh` (verification scripts, TUI, some installers); the provisioner (`audit`, `harden`, `fix`, and with `harden` `make install-stack` and the TUI's install entry) needs apt and stops; not tested in CI |
| Fedora 39+ | ❌ | Not supported — no dnf backend in the provisioner |
| openSUSE | ❌ | Not supported — no zypper backend in the provisioner |
| Others | ❌ | Not supported |

Contributions to add or test other package managers are welcome via PR.

---

🧭 **Navigation:** ⬅️ [Previous: Hardening Guide](Hardening-Guide.md) · 🏠 [Home](Home.md) · ➡️ [Next: CLI & Script Reference](CLI-&-Script-Reference.md)
