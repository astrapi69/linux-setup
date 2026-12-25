# 💡 Contributing

> Development is paused after release 1.0.0: an issue or a pull request may stay unanswered.

Contributions are welcome — please follow the working agreement:

1. **Open an issue first** (English is the project language). Describe the
   problem, affected files and priority (P0–P3 labels).
2. **Branch from `develop`**: `feat/…`, `fix/…`, `docs/…`.
3. **Tests first (TDD)**: add the failing test (bats for shell, pytest for
   Python), then implement until green.
4. **Run the gates locally**: `make test`, `make lint`.
5. **Open a PR to `develop`** referencing the issue (`Refs #n` / `Closes #n`).
   CI must be green; feature branches are deleted on merge.
6. **Update the wiki** (`docs/wiki/`) in the same PR when behavior changes.

## Shell guidelines

- `set -euo pipefail`, quote variables, pass `shellcheck --severity=error`
- Format with `shfmt -i 2 -ci`
- Reuse `scripts/common.sh` helpers (incl. `backup_config` before config changes)

## Python / GUI guidelines

- Keep UI logic in `gui/main_window.py`; Qt-free logic in separate modules
- Use async/await for backend calls
- New D-Bus methods: update the contract XML and add tests; state-changing
  methods must enforce polkit (`backend/auth.py`) and the consent flow

## Security issues

Please report vulnerabilities privately to the maintainer rather than in
public issues; [SECURITY.md](../../SECURITY.md) names the two ways. No answer
and no fix is promised.

---

🧭 **Navigation:** ⬅️ [Previous: FAQ & Troubleshooting](FAQ-&-Troubleshooting.md) · 🏠 [Home](Home.md)
