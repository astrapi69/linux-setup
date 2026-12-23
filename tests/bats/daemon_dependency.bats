#!/usr/bin/env bats
# What harden installs into the daemon's venv: its one dependency, dbus-next.
# The venv is a stand-in: bin/python runs the system python3 on a
# site-packages directory this test fills, and bin/pip only records its
# arguments, so nothing is downloaded. Runs as root on the disposable CI
# runner; skipped everywhere else, because harden installs below
# /usr/local/lib and /etc.

LS_BASE=/usr/local/lib/linux-setup
VENV=/usr/local/lib/linux-setup/venv
SITE=/usr/local/lib/linux-setup/venv/lib/python3.12/site-packages

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # No venv creation, but the real python3 for the report writers.
  printf '#!/usr/bin/env bash\n[ "${1:-}" = "-m" ] && exit 0\nexec /usr/bin/python3 "$@"\n' > "$STUB/python3"
  chmod +x "$STUB/python3"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # A tree left by another test file would bring its own venv.
  sudo rm -rf "$LS_BASE"
  make_venv
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf "$LS_BASE"
  rm -rf "$STUB"
}

# make_venv - the stand-in venv, with an empty site-packages. Its pip
# appends "venv-pip <args>" to CALLS and exits with the status in
# $STUB/pip-status (0 when that file is missing).
make_venv() {
  mkdir -p "$STUB/venv-bin"
  printf '#!/bin/sh\nPYTHONPATH=%s exec /usr/bin/python3 -S "$@"\n' "$SITE" > "$STUB/venv-bin/python"
  printf '#!/bin/sh\necho "venv-pip $*" >> %s\n[ -f %s ] && exit "$(cat %s)"\nexit 0\n' \
    "$CALLS" "$STUB/pip-status" "$STUB/pip-status" > "$STUB/venv-bin/pip"
  sudo install -d -m 0755 "$VENV/bin" "$SITE"
  sudo install -m 0755 "$STUB/venv-bin/python" "$VENV/bin/python"
  sudo install -m 0755 "$STUB/venv-bin/pip" "$VENV/bin/pip"
}

# put_dbus_next <version> - an installed dbus-next of that version in the
# stand-in venv: the package and its dist-info, as pip leaves them.
put_dbus_next() {
  local meta="$STUB/METADATA"
  printf 'Metadata-Version: 2.1\nName: dbus-next\nVersion: %s\n' "$1" > "$meta"
  : > "$STUB/__init__.py"
  sudo install -d -m 0755 "$SITE/dbus_next" "$SITE/dbus_next-$1.dist-info"
  sudo install -m 0644 "$STUB/__init__.py" "$SITE/dbus_next/__init__.py"
  sudo install -m 0644 "$meta" "$SITE/dbus_next-$1.dist-info/METADATA"
}

harden() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  echo "$output" | tail -n 15
  [ "$status" -eq 0 ]
  [[ "$output" == *"Done. Logs under:"* ]]
}

pip_calls() {
  grep '^venv-pip ' "$CALLS" || true
}

@test "harden installs dbus-next into a daemon venv that lacks it" {
  harden
  # One install, from the requirements file in the installed tree, with
  # pip's hash check and without dependencies.
  [ "$(pip_calls)" = "venv-pip install --quiet --require-hashes --no-deps -r $LS_BASE/packaging/daemon-requirements.txt" ]
  cmp "$REPO_ROOT/packaging/daemon-requirements.txt" "$LS_BASE/packaging/daemon-requirements.txt"
}

@test "harden makes no install call when the daemon venv holds dbus-next 0.2.3" {
  put_dbus_next 0.2.3
  harden
  [ -z "$(pip_calls)" ]
}

@test "harden replaces another version of dbus-next in the daemon venv" {
  put_dbus_next 0.2.2
  harden
  [ "$(pip_calls)" = "venv-pip install --quiet --require-hashes --no-deps -r $LS_BASE/packaging/daemon-requirements.txt" ]
}

@test "a failed install of dbus-next is reported and harden goes on" {
  echo 1 > "$STUB/pip-status"
  harden
  [ "$(pip_calls | wc -l)" -eq 1 ]
  [[ "$output" == *"dbus-next install failed"* ]]
}
