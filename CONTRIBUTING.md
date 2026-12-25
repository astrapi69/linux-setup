# Contributing to linux-setup

Thank you for considering contributing to linux-setup! This project provides
security hardening scripts, a D-Bus backend, and a GUI for Linux systems.

Development is paused after release 1.0.0 (see the [README](README.md)): an
issue or a pull request may stay unanswered.

## Getting Started

1. Fork the repository and clone your fork.
2. Create a feature branch: `git checkout -b fix/your-change`
3. Make your changes and test them.
4. Commit with a conventional message: `fix(scope): description (#issue)`
5. Push and open a pull request against `develop`.

## Code Style

### Shell scripts

- All scripts must start with `#!/usr/bin/env bash` and use `set -euo pipefail`.
- Scripts are linted with `shellcheck` (severity error) and checked with `bash -n`
  in CI; a non-blocking CI job lists the files `shfmt -i 2 -ci` would reformat.
- Use the `log()`, `warn()` and `err()` helpers where available (see `scripts/common.sh`).
- Avoid `bash -lc` with user input or JSON-derived strings.
- Quote all variable expansions (`"$VAR"` not `$VAR`).

### Python

- Python code must be compatible with Python 3.10+.
- Tests are written with `pytest`.

## Testing

### Shell tests (Bats)

- Bats tests live in `tests/bats/`.
- Pin tests follow the RL-002 pattern: commit 1 pins today's (defective) behaviour,
  commit 2 (the fix) flips the assertions.
- Use stubbed `PATH` for commands like `apt`, `ufw`, `systemctl`, etc. A test that
  runs a script as root or writes outside its temporary directory touches the
  real system: it runs only on the CI runner and starts with the guard line
  described in [Development](docs/wiki/Development.md#running-tests).

### Python tests

- Python tests live in `tests/python/`.
- Use `pytest` with `tmp_path` and `monkeypatch` for isolation.

## Commit Messages

Use conventional commits:

```
fix(scripts): make chkrootkit cron mail recipient configurable (#21/A6)
feat(backend): add timeout to subprocess.run (#10/C7)
test: add coverage tests for Issue #10 findings (#10)
```

## Security

If you find a security vulnerability, please see [SECURITY.md](SECURITY.md)
for reporting instructions. Do not open public issues for security problems.

## Pull Request Process

1. Ensure all CI checks pass (bats, python tests, shellcheck, CodeQL).
2. Update `CHANGELOG.md` if your change is user-visible.
3. Request review from a maintainer.
4. Squash commits before merge if requested.

## License

By contributing, you agree that your contributions will be licensed under the
project's license.
