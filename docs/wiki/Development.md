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
| `backend/` | Python: D-Bus daemon and unified CLI, auth, services (`services.py`, runs the scripts), storage (`storage/`: settings, run state, report, run files, backups), model (`core/`), checks (`validation/`) |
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
make test-bats     # shell tests; the root tests are skipped outside CI
make test-python   # python tests
```

The bats tests that run the provisioning scripts as root install and delete
files below `/etc`, `/usr/local/lib`, `/var/log` and `/var/backups`, and one
overwrites `/etc/ssh/sshd_config`. They are meant for the disposable CI runner
only. Each of them starts with
`[ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"`,
and the `teardown` of a skipped test deletes nothing outside its own temporary
directory. A local `make test-bats` therefore runs only the harmless tests
(checks of source files, fixtures and stubbed scripts that do not run as root)
and reports the others as skipped. To run a root test, push the branch and let
the CI workflow run it; do not set `GITHUB_ACTIONS` by hand on a machine you
use. A new bats test that needs `sudo`, runs a repository script as root or
writes outside its own temporary directory must start with the same guard line.

In CI the bats suite runs in four parts, each on a runner of its own (the
jobs `bats part 1 of 4` to `bats part 4 of 4`): the root tests change the
system they run on, so they cannot run side by side on one machine.
`tests/split-bats-files.sh` deals the files to the parts, largest file first,
so every file is in exactly one part and the parts are about even; a new bats
file needs no entry anywhere. The check `bats smoke tests`, which the branch
protection requires, is green only when every part succeeded. Because the
parts run on separate machines, a bats file must not rely on what another
file left behind.

A pull request that changes only Markdown files (`*.md`) does not wait for the
root tests: its bats job runs only the bats files that read documentation,
which are the ones that name `docs/` or the path of a Markdown file
(`tests/select-bats-files.sh` makes the choice and prints the reason into the
job's log). The python tests and the other jobs run as always, and the push
to `develop` after the merge runs the whole bats suite. A bats test that
reads a page of this documentation therefore names the page by its path
below `docs/`.

One case needs the real `aide`: the configuration check in
`tests/bats/aide019_compat.bats`, which is skipped where `aide` is missing.
When the whole suite runs, the first of the four parts installs `aide` after
its own files and runs that file once more, and fails if a case still skips.
`aide` is not installed before them: the root tests run harden with a
stand-in `apt`, and with a real `aide` in `PATH` each of those runs would go
on to initialise an AIDE database. The Falco rules check
(`tests/bats/falco_rules_valid.bats`) stays skipped in CI; Falco is not
installed there.

## Acceptance run

The acceptance run measures the roadmap's criteria (issue #79) the way a
user meets them: the commands as this wiki gives them, on a fresh machine,
with the outcome checked by the system's own tools (`ufw`, `sshd -T`,
`sysctl`, `systemctl`, `auditctl`, `busctl`, ...), without stubs. Its cases
are in `tests/acceptance/`; the table of every criterion, the case that
measures it and what a hosted runner cannot show is
[tests/acceptance/README.md](../../tests/acceptance/README.md).

It runs only in GitHub Actions, in the workflow `Acceptance`
(`.github/workflows/acceptance.yml`), each job on a fresh GitHub-hosted
runner: on a pull request that changes `tests/acceptance/` or the workflow,
and when started by hand (`workflow_dispatch`:
`gh workflow run acceptance.yml --ref <branch>`), for example on the commit
of a release. It is not a required check.

Never run it on a workstation or any machine you want to keep: it hardens
the machine for real (firewall, sshd, PAM, sysctl, packages, systemd units).
Every file of it refuses to run outside a GitHub-hosted runner started by
that workflow, and no Makefile target, `make test` or `make test-bats`
runs it.

## GUI development

- Entry point: `gui/app.py` (`linux-setup-gui` script from `pyproject.toml`)
- Keep Qt-free logic in separate modules (`gui/consent.py`,
  `gui/settings_logic.py`) so it stays testable in CI (no PySide6 there).
- Use async/await for backend calls; the event loop is qasync.

---

🧭 **Navigation:** ⬅️ [Previous: GUI Dashboard (Qt)](GUI-Dashboard-(Qt).md) · 🏠 [Home](Home.md) · ➡️ [Next: FAQ & Troubleshooting](FAQ-&-Troubleshooting.md)
