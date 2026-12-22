# 🧑‍💻 Development

## Setup

```bash
poetry install --with gui   # GUI extras (PySide6, dbus-next, qasync)
make deps                   # tooling deps where applicable
```

## Structure

| Path | Purpose |
|------|---------|
| `scripts/` | Shell: provisioning, verification, checks, installers, TUI |
| `backend/` | Python: D-Bus daemon, backend library, unified CLI, auth, settings |
| `gui/` | Qt GUI (app, main window, settings dialog, consent formatting) |
| `security/config/` | Baselines: fail2ban, auditd, sysctl, SSH, Falco, AIDE, allowlist |
| `security/profiles/` | desktop / server / minimal profile definitions |
| `security/systemd/` | Canonical unit files (single source of truth) |
| `packaging/` | D-Bus conf, polkit policy |
| `tests/bats/`, `tests/python/` | Shell and Python tests |
| `docs/wiki/` | This documentation (kept in sync with the code) |

## Workflow (working agreement)

1. **Issues first** — every change starts from an issue (English).
2. **Tests first (TDD)** — write the failing test, then the implementation.
3. **GitFlow** — feature branches from `develop`, PRs with green CI,
   auto-delete on merge; releases via `release/*` → `main` + tag → back-merge.
4. **Quality gates** — `make test`, `make lint` (shellcheck severity=error,
   shfmt, bash -n); CI additionally runs CodeQL, gitleaks, GitGuardian, Socket.
5. **Docs** — update `docs/wiki/` in the same PR when behavior changes.
   Every page ends with the standard navigation footer
   (⬅️ Previous · 🏠 Home · ➡️ Next) following the reading order in
   `_Sidebar.md`; keep it when adding pages.

## Running tests

```bash
make test          # everything
make test-bats     # shell tests (some need passwordless sudo, like CI)
make test-python   # python tests
```

## GUI development

- Entry point: `gui/app.py` (`linux-setup-gui` script from `pyproject.toml`)
- Keep Qt-free logic in separate modules (`gui/consent.py`,
  `gui/settings_logic.py`) so it stays testable in CI (no PySide6 there).
- Use async/await for backend calls; the event loop is qasync.

---

🧭 **Navigation:** ⬅️ [Previous: GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md) · 🏠 [Home](Home.md) · ➡️ [Next: FAQ & Troubleshooting](FAQ-&-Troubleshooting.md)
