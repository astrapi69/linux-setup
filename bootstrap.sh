#!/usr/bin/env bash
###############################################################################
# bootstrap.sh — development environment bootstrap for linux-setup.           #
#                                                                             #
# The repository ships complete; this script prepares a dev machine:          #
# checks required tools, installs dev tooling and GUI dependencies.           #
# (Historically this created the empty repo skeleton — obsolete now.)         #
###############################################################################

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

echo "== linux-setup development bootstrap =="

# --- required tools ---------------------------------------------------------
missing=()
for tool in bash git python3 jq; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if ((${#missing[@]})); then
  echo "ERROR: missing required tools: ${missing[*]}" >&2
  echo "Install them first (e.g. sudo apt-get install -y ${missing[*]})" >&2
  exit 1
fi
echo "OK required tools present (bash, git, python3, jq)"

# --- dev tooling (bats, shellcheck, shfmt, pytest) ---------------------------
if command -v make >/dev/null 2>&1; then
  echo "== Installing dev tooling (make deps) =="
  make deps
else
  echo "WARNING: make not found; install bats/shellcheck/shfmt/pytest manually" >&2
fi

# --- GUI dependencies (optional) ---------------------------------------------
if command -v poetry >/dev/null 2>&1; then
  echo "== Installing GUI dependencies (poetry install --with gui) =="
  poetry install --with gui
else
  echo "NOTE: poetry not found; for the GUI install it and run: poetry install --with gui"
fi

# --- sanity check -------------------------------------------------------------
echo "== Running syntax check on all shell scripts =="
for s in $(git ls-files '*.sh'); do
  bash -n "$s" || exit 1
done
echo "OK all shell scripts have valid syntax"

echo ""
echo "Bootstrap complete. Next steps:"
echo "  make test     # run the test suite"
echo "  make lint     # run lint checks"
echo "  make help     # all available targets"
