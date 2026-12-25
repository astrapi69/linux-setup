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

## Architecture

The work is done by the shell scripts and the tools they call; the Python
code runs them, keeps what they report and offers it to the user (issue
#146). `backend/` and `gui/` are layered, and a layer imports only the layers
below it. `tests/python/test_dependency_rules.py` reads every module of the
two packages with `ast`, nested imports included, and fails on any import
the table does not allow. No break of the rules is left; a new one fails the
test.

| Layer | Modules | May import |
|-------|---------|------------|
| core | `backend/core/`: findings and check reports (`findings.py`), the plan (`plan.py`), the fix catalog (`fixes.py`), the settings and their defaults (`settings_schema.py`), the texts (`texts.py`) | the standard library and core; no `open()`, no `subprocess`, no `os.environ` |
| validation | `backend/validation/`: checks of a document, a setting or a name against the model | core and the standard library |
| storage | `backend/storage/`: settings, run state, report, run files, backups | core, validation |
| services | `backend/services.py`: runs the scripts | core, validation, storage |
| interfaces and auth | `backend/linux_setupd.py` (the daemon), `backend/linux_setup_cli.py` (the CLI), `backend/auth.py` (polkit) | services, core, validation, storage, auth; never `gui` |
| gui-logic | the Qt-free modules of `gui/` (`audit_actions.py`, `findings_logic.py`, `settings_logic.py` and the others; the test's `LAYERS` names each) | core and each other; no Qt |
| gui-adapter | `gui/backend_client.py` | core, gui-logic, and from storage only the user's settings store (`user_store`) |
| gui-widgets | `gui/app.py`, `gui/main_window.py`, `gui/settings_dialog.py` | the GUI modules only; nothing from `backend` |

So the GUI reaches the system only through the daemon's D-Bus interface,
and its own settings only through `gui/backend_client.py`: the settings
as a dict through `BackendClient.user_settings()`, read anew at each call,
and the store the settings dialog writes through `user_settings_store()`. The logic it shows is in the Qt-free modules, which the
tests import without PySide6. A module below `backend/core/`,
`backend/validation/` or `backend/storage/` has the layer of its package; any
other new module of `backend/` or `gui/` needs a line in the test's table
(`LAYERS`), or the test names it as a module without a layer.

**The daemon's boundary.** What a script wrote is checked against the model
before the daemon hands it on (`backend/linux_setupd.py`, `_checked_plan`,
`_checked_report`, `_checked_run`):

- A plan (Preview, Harden) that the model refuses becomes the error document
  `run_plan` builds when no plan could be made, `{"error": ..., "actions": []}`.
  Preview binds no consent to it, and Harden refuses with `PlanChanged`.
- A check report (ProcessCheck, AideCheck, ComplianceScan) that the model
  refuses becomes the error document of a check that left no report,
  `{"error": ..., "findings": []}`, with the script's `output`.
- A run (Audit, Harden, Fix) or the stored last run (GetLatest) whose findings
  the model refuses goes back without its `findings` list and with
  `findings_error`. The GUI then says the findings are unknown, never that
  there are none.

The error text names each problem by its place in the document and the
model's words (`findings[2].severity is not one of info, low, medium, high`),
at most three and then how many more, and never repeats a value of the
document. An error document the backend built itself passes as it is. The
arguments are checked before polkit is asked: a profile by
`check_profile_name`, the profile of ComplianceScan by
`check_compliance_profile` (the form of an XCCDF profile id or its short
name; the script refuses an id its datastream does not list), each in
`backend/validation/names.py`.

**Where a change goes:**

- A new finding: the script that finds it writes it with the five fields of
  `backend/core/findings.py` (`id`, `title`, `severity`, `status`, `source`).
  `tests/python/test_validation_findings.py` checks every producer against
  that model. A finding that can be fixed also gets its entry in
  `backend/core/fixes.py` and its case in the fix handler of
  `scripts/provision-security.sh`; `tests/python/test_core_fixes.py` binds the
  two to each other and to the wiki's list of fixable findings.
- A new setting: its schema and default in `backend/core/settings_schema.py`
  (user or system), its rule in `backend/validation/settings.py` if the
  schema's types and choices are not enough, and for a system setting what
  applies it in `services.apply_system_setting`. The settings store checks
  every value against the schema; the GUI's settings dialog
  (`gui/settings_dialog.py`) needs a field for it.
- A new daemon method: the method in `backend/dbus-interfaces/org.astrapi.LinuxSetup1.xml`
  and in `LinuxSetupService`, its polkit action in `AUTHORIZATION`
  (`tests/python/test_daemon_method_authorization.py` fails without it), a
  guard in `GUARDS` when it starts a script, the check of what it hands back
  when a script wrote it, and its call in `gui/backend_client.py`: with
  `flags=CLICK` for a call a person starts, so polkit may ask for a password,
  or `flags=NO_PROMPT` for one nobody started, such as a refresh or a poll
  (`tests/python/test_polkit_interaction.py` lists every call). The work itself goes into `backend/services.py` or a
  script.

**The one `sys.path` change.** `backend/linux_setup_cli.py` can be started as a
file, `python3 backend/linux_setup_cli.py`, from a checkout or the installed
tree (issue #110). Python then puts `backend/` first on `sys.path`, not the
tree root, and the CLI's relative imports need the package. Started that way,
the file puts the tree root on the path and runs the module
`backend.linux_setup_cli` instead (PEP 366); started as the entry point
`linux-setup` or as the module, it does nothing of the kind. The daemon runs as
the module `backend.linux_setupd` of the installed tree
(`security/systemd/linux-setupd.service`). The file start is covered on the CI
runner by `tests/python/test_cli_entrypoint.py` and the bats files
`fix_through_backend.bats`, `run_reads_its_own_json.bats` and
`fresh_system_deps.bats`; dropping the bootstrap would drop that start.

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
