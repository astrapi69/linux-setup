#!/usr/bin/env bats
# Tests for issue #108: harden must deploy the D-Bus daemon stack.
# polkit policy + D-Bus conf + root-owned backend + venv + systemd unit.
# TDD: written before the implementation. Runs under sudo on the
# disposable CI runner; python3 is stubbed so no network/venv is needed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # Other harden tests may have created a real venv already; remove it so
  # the creation path is exercised deterministically.
  # Only the CI runner is disposable: the harden tests are skipped elsewhere
  # (run_harden), so setup and teardown leave the real system alone there.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -rf /usr/local/lib/linux-setup/venv
  fi
}

teardown() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
    sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
    sudo rm -f /etc/systemd/system/linux-setupd.service
    sudo rm -rf /usr/local/lib/linux-setup/backend
    sudo rm -rf /usr/local/lib/linux-setup/venv
  fi
  rm -rf "$STUB"
}

run_harden() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
}

@test "canonical linux-setupd unit exists and uses the root-owned install" {
  local unit="$REPO_ROOT/security/systemd/linux-setupd.service"
  [ -f "$unit" ]
  run grep "^ExecStart=" "$unit"
  [[ "$output" == *"/usr/local/lib/linux-setup/venv/bin/python"* ]]
  # The daemon is the module backend.linux_setupd of the installed tree:
  # python's -m puts the working directory first on sys.path.
  [[ "$output" == *" -m backend.linux_setupd" ]]
  [[ "$output" != *"$REPO_ROOT"* ]]
  run grep "^WorkingDirectory=" "$unit"
  [ "$output" = "WorkingDirectory=/usr/local/lib/linux-setup" ]
}

@test "harden installs the polkit policy" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy ]
  cmp "$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy" \
      /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
}

@test "harden installs the D-Bus conf" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf ]
}

@test "harden installs the backend root-owned" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /usr/local/lib/linux-setup/backend/linux_setupd.py ]
  [ -f /usr/local/lib/linux-setup/backend/auth.py ]
  [ "$(stat -c '%U' /usr/local/lib/linux-setup/backend/linux_setupd.py)" = "root" ]
}

# The tracked python files and interface XML below backend/, relative to
# backend/, one per line. A git pathspec's * also matches the directory
# separator (gitglossary(7)), so this reaches every sub-package.
tracked_backend_files() {
  git -C "$REPO_ROOT" ls-files -- 'backend/*.py' 'backend/*.xml' | sed 's|^backend/||' | sort
}

@test "harden installs the tracked backend tree root-owned and no byte-code cache" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  # A copy of the checkout with the byte-code cache a python run leaves there.
  local checkout="$STUB/checkout"
  mkdir -p "$checkout"
  cp -a "$REPO_ROOT/." "$checkout/"
  mkdir -p "$checkout/backend/__pycache__"
  : > "$checkout/backend/__pycache__/auth.cpython-312.pyc"
  sudo rm -rf /usr/local/lib/linux-setup/backend
  run sudo env PATH="$STUB:$PATH" bash "$checkout/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  local base=/usr/local/lib/linux-setup/backend installed expected
  installed="$(cd "$base" && find . -type f | sed 's|^\./||' | sort)"
  expected="$(tracked_backend_files)"
  [[ "$expected" == *"dbus-interfaces/org.astrapi.LinuxSetup1.xml"* ]]
  [ -n "$expected" ]
  [ "$installed" = "$expected" ]
  # Directories 0755, files 0644, everything owned by root.
  run find "$base" \( -type d ! -perm 0755 \) -o \( -type f ! -perm 0644 \) -o ! -user root -o ! -group root
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "harden over an installed backend leaves the tree the checkout has" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  local base=/usr/local/lib/linux-setup/backend
  run_harden
  [ "$status" -eq 0 ]
  # What an earlier harden left that the checkout no longer has: a module,
  # a sub-package and the byte-code cache a run of the daemon writes; and
  # the two modules of the layout before issue #146, which became
  # services.py and storage/settings.py.
  sudo mkdir -p "$base/retired_pkg" "$base/__pycache__"
  sudo touch "$base/retired_module.py" "$base/retired_pkg/__init__.py" \
    "$base/__pycache__/retired_module.cpython-312.pyc" \
    "$base/linux_setup_backend.py" "$base/settings.py"
  run_harden
  [ "$status" -eq 0 ]
  # Every tracked file is installed as the checkout has it.
  local file
  while IFS= read -r file; do
    cmp "$REPO_ROOT/backend/$file" "$base/$file"
  done < <(tracked_backend_files)
  # What the checkout no longer has is removed: the installed files are the
  # tracked ones, and no directory is left without its files.
  local installed
  installed="$(cd "$base" && find . -type f | sed 's|^\./||' | sort)"
  [ "$installed" = "$(tracked_backend_files)" ]
  [ ! -e "$base/linux_setup_backend.py" ]
  [ ! -e "$base/settings.py" ]
  [ ! -e "$base/retired_pkg" ]
  [ ! -e "$base/__pycache__" ]
}

@test "harden creates the daemon venv and enables the service" {
  run_harden
  [ "$status" -eq 0 ]
  grep -q "^python3 -m venv /usr/local/lib/linux-setup/venv" "$CALLS"
  [ -f /etc/systemd/system/linux-setupd.service ]
  grep -q "^systemctl enable --now linux-setupd" "$CALLS"
}

@test "polkit policy has a single source of truth" {
  [ ! -d "$REPO_ROOT/backend/polkit" ]
  [ -f "$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy" ]
}

@test "venv pip install is skipped when dbus_next is already present" {
  grep -q 'import dbus_next' "$REPO_ROOT/scripts/provision-security.sh"
}
